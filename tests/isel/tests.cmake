# SPDX-License-Identifier: GPL-3.0-or-later
# SPU -> x86-64 lane by lane (src/isel/x86vec.lisp, spux86l.lisp): the lane tiles off the SDM,
# every lane covering proved by SAT (lane and register), the identities, mutants refuted
xspe_eval_test(isel_spux86l ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${CMAKE_CURRENT_LIST_DIR}/spux86l.lisp)
# the low w bits of a mask: an operand already wrapped to them is not wrapped again (#781)
xspe_eval_test(isel_masknarrow ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/masknarrow.lisp)
# a lane body's LETs put in as a DAG, the lane cover's walks reading it once, the search's memos bounded
xspe_eval_test(isel_lanedag ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/lanedag.lisp)
xspe_eval_test(isel_x86vec_dedup ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${CMAKE_CURRENT_LIST_DIR}/x86vec_dedup.lisp)
# a plan of lanes on registers twice as wide: each form's on a ymm proved, a table that is wrong refused
xspe_eval_test(isel_ymmlanes ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${CMAKE_CURRENT_LIST_DIR}/ymmlanes.lisp)
# a value assembled field by field: fields of one value merged, a constant added once, a common term out of a
# choice (tile.lisp's FIELD-SUM-ALTERNATIVES ...), each spelling proved, the x86-64 lane cover of a float's fields
xspe_eval_test(isel_lanefields ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/lanefields.lisp)
# the lanes of a register folded by max, min or + (A64's UMAXV ... SMINV, ADDV, SADDLV, UADDLV) as lane maps beside
# shifts down (tile.lisp's LANE-FOLD-TREE): each lane count and width proved against the chain, the x86-64 covers
xspe_eval_test(isel_lanefold ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/lanefold.lisp)
# lane maps that move whole lanes of two registers by their index (A64's UZP1, ZIP1, TRN2) as their bytes moved, the
# pairwise ADDP and SMAXP as lane maps of two such gathers (permute.lisp): each size, Q 1 and 0, the x86-64 plans proved
xspe_eval_test(isel_lanegather ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/lanegather.lisp)
# a 32-bit lane map through binary64: its even and odd lanes in 64-bit lanes (a mask and a shift), not byte gathers
xspe_eval_test(isel_widen ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/widen.lisp)
# the field spellings in the scalar cover (VOCABULARY-ALTERNATIVES' :i64 kind): a single's double in one register
xspe_eval_test(isel_scalarfields ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/scalarfields.lisp)
# a sign-bit count as a leading-zero count and a byte function as two nibble lookups (bytefn.lisp): the splits,
# the identity proved, the x86-64 covers of A64's CNT, RBIT, CLZ and CLS lanes and of a CLS, each plan proved
xspe_eval_test(isel_bytefn ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/bytefn.lisp)
# the normalized vocabulary as isel reads it (docs/norm.md), on core's test ISA
xspe_eval_test(isel_norm ${XSPE_CORE} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/tests/core/nisa.lisp ${CMAKE_CURRENT_LIST_DIR}/norm.lisp)
# what no source describes (UNSOURCED): refused by name as a guest's, no tile as a host's, the sourced cases planned
xspe_eval_test(isel_unsourced ${XSPE_CORE} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/tests/core/unsisa.lisp ${CMAKE_CURRENT_LIST_DIR}/unsourced.lisp)
# the instruction word read as its fields, a lane map's binding list, a raise beside a store (symexec)
xspe_eval_test(isel_insnword ${XSPE_CORE} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/tests/core/nisa.lisp ${CMAKE_CURRENT_LIST_DIR}/insnword.lisp)
# a chain of bindings stays a DAG through canon, symexec's guards and the static fold (dagchain.lisp)
xspe_eval_test(isel_dagchain ${XSPE_CORE} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/tests/core/nisa.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dagchain.lisp)
# register views (DEFREGS :alias, :join) read as the bits of their files: one place, chains through two
# names proved
xspe_eval_test(isel_rview ${XSPE_CORE} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/tests/core/rview.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rview.lisp)
# verify-plans compares declared :registers (:write ...) files between cpu and cpu-call
add_test(NAME isel_verify_call_regs
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_verify_call_regs.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${XSPE_ISEL_CORE}
        ${CMAKE_CURRENT_LIST_DIR}/verifycall.lisp)
set_tests_properties(isel_verify_call_regs PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
# the PPU's float instructions under an hle build (the kit's, tests/isa/spu/hlebuild.lisp after core) and what
# keeps each from x86-64 code (the float work's yardstick)
xspe_eval_test(isel_ppu_floats ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp ${XSPE_PPC} ${XSPE_SPU}
    ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_x86_tiles}
    ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${CMAKE_CURRENT_LIST_DIR}/ppufloats.lisp)
xspe_eval_test(isel_ppu ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${isel_ppu_plans} ${CMAKE_CURRENT_LIST_DIR}/ppu.lisp)
set_property(TEST isel_ppu APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
find_program(XSPE_SPIRV_VAL spirv-val)
find_library(XSPE_VULKAN_LIB vulkan)
# 6502 -> 6502: one description as guest and host (src/isel/m65.lisp,
# pair.lisp), the NMOS 6502's tiles priced by their cycles, every
# covering against the guest instruction on random state
xspe_m6502_files(isel_m65_l mos6502 OFF)
xspe_eval_test(isel_m65 ${XSPE_CORE} ${isel_m65_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_M65}
    ${CMAKE_CURRENT_LIST_DIR}/m65.lisp)
# 6502 -> the CDC 6600 with no pair file (src/isel/writeplan.lisp, flagview.lisp): each write of each instruction
# covered alone and proved, the flags as registers and D a static choice of the block; each refusal's reason
xspe_cdc60_files(isel_m65c60_l "cdc6600" ON)
xspe_eval_test(isel_m65c60auto ${XSPE_CORE} ${isel_m65_l} ${isel_m65c60_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/m65c60au.lisp)
set_tests_properties(isel_m65c60auto PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_m65c60auto OPTS --workers ${XSPE_CTIL_WORKERS})
# an instruction with one write refused keeps its other writes' plans
xspe_eval_test(isel_m65c60refused ${XSPE_CORE} ${isel_m65_l} ${isel_m65c60_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/m65c60rf.lisp)
# 6502 host tiles derived from src/isa/m6502 DEFOP/DEFINSNs (src/isel/m65.lisp): semantic soundness and encode/decode round-trip
xspe_eval_test(isel_m65tiles ${XSPE_CORE} ${isel_m65_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_M65}
    ${CMAKE_CURRENT_LIST_DIR}/m65tiles.lisp)
# REGISTER-FIELD-NAMES made once per ISA, the 6502's empty answer too
# HP Saturn -> HP Saturn: one description as guest and host (src/isel/hps.lisp, pair.lisp), the tiles
# priced by the generic CPU model (src/isa/saturn/cost.lisp)
xspe_saturn_files(isel_hps_l "lr2;lk7;lf2")
xspe_eval_test(isel_hps ${XSPE_CORE} ${isel_hps_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_HPS}
    ${CMAKE_CURRENT_LIST_DIR}/hps.lisp)
# CDC 12-bit -> CDC 12-bit: one description as guest and host (src/isel/c12.lisp,
# pair.lisp), each model's tiles priced by its times; the 160's code on the
# 160-A and on the 6000's PP besides
xspe_cdc12_files(isel_c12_l "cdc160;cdc160a;pp6000;pp170" ON)
xspe_eval_test(isel_c12 ${XSPE_CORE} ${isel_c12_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C12}
    ${CMAKE_CURRENT_LIST_DIR}/c12.lisp)
xspe_eval_test(isel_c12tiles ${XSPE_CORE} ${isel_c12_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C12}
    ${CMAKE_CURRENT_LIST_DIR}/c12tiles.lisp)
# CDC 60-bit -> CDC 60-bit (src/isel/c60.lisp, pair.lisp): the 6600 and the
# 865 on themselves, the 6600's code on the 865
xspe_cdc60_files(isel_c60_l "cdc6600;cyber865" ON)
xspe_eval_test(isel_c60 ${XSPE_CORE} ${isel_c60_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/c60.lisp)
# CDC 48-bit -> CDC 48-bit (src/isel/c48.lisp, pair.lisp): the 1604 on itself,
# A, Q and store results under b 0
xspe_cdc48_files(isel_c48_l "cdc1604" ON)
xspe_eval_test(isel_c48 ${XSPE_CORE} ${isel_c48_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C48}
    ${CMAKE_CURRENT_LIST_DIR}/c48.lisp)
xspe_eval_test(isel_c48tiles ${XSPE_CORE} ${isel_c48_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C48}
    ${CMAKE_CURRENT_LIST_DIR}/c48tiles.lisp)
# CDC 16-bit -> CDC 16-bit (src/isel/c16.lisp, pair.lisp): the 1700 on itself,
# and the Cyber 18 on itself, A, Q and store results in the storage mode
xspe_cdc16_files(isel_c16_l "cdc1700;cy18" ON)
xspe_eval_test(isel_c16 ${XSPE_CORE} ${isel_c16_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C16}
    ${CMAKE_CURRENT_LIST_DIR}/c16.lisp)
xspe_eval_test(isel_c16tiles ${XSPE_CORE} ${isel_c16_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C16}
    ${CMAKE_CURRENT_LIST_DIR}/c16tiles.lisp)
# the generic part of G10 (RV32I on the UNIVAC 1219): a sign extension and a MIN that ranges make no-ops fold
# (SIMP), and a shift by a register count refused with its name (GUEST-SEARCH-ENTRY)
xspe_eval_test(isel_shiftrange ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/shiftrange.lisp)
# core's identities (src/core/rules.lisp) proved, and SIMP's normal form of a NOT of tests (an address map's guard)
xspe_eval_test(isel_corerules ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/corerules.lisp)
# the UNIVAC 1219's words (src/isa/u1219): a right shift by a constant has a range (CONST-RANGE), core's
# (ones n) folds (SIMP), its one's complement add written with no all-ones form left
xspe_u1219_files(isel_u1219_l "u1219")
xspe_eval_test(isel_u1219fold ${XSPE_CORE} ${isel_u1219_l} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/u1219fold.lisp)
# DEFINSN host unify hook: negated nested patterns ((- (wrap k var)), (- (logand var m))) without escaping LABELS
xspe_eval_test(isel_unifyhook ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/unifyhook.lisp)
xspe_eval_test(isel_regnames ${XSPE_CORE} ${isel_m65_l} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/regnames.lisp)
# RV64 -> RV64: one description as guest and host (src/isel/rv64.lisp,
# pair.lisp), every covering against the guest instruction on random inputs
xspe_eval_test(isel_rv64 ${XSPE_CORE} ${XSPE_RV64} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${CMAKE_CURRENT_LIST_DIR}/rv64.lisp)
# proofs instead of samples (src/isel/prove.lisp): the bit-blaster against
# CL, identities, and every integer covering of the CPU pairs proved by SAT (isel_prove is registered after grvspv_plans)
xspe_eval_test(isel_prove_rv64 ${XSPE_CORE} ${XSPE_RV64} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${CMAKE_CURRENT_LIST_DIR}/proverv.lisp)
# the prover where a value or a store is read only where an assumption or a choice holds: a shift count
# bounded by the assumption (A64's DecodeBitMasks), a static choice of stores, refusals where it cannot
xspe_eval_test(isel_proveguard ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/proveguard.lisp)
# the exact quotient that a GS triangle's pixel takes in 32 bits (src/isa/gs/pixel.lisp, GS-VALUE), each step proved
xspe_eval_test(isel_gsplane ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/gsplane.lisp)
# sums the prover flattens through byte shifts and deposits: x86-64 trees of lane adds (PADDB ... beside PSRLDQ and
# PALIGNR) proved against the chain of the lanes' sum, at the lanes' width and at twice it; a wrong sum refuted
xspe_eval_test(isel_provesums ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/provesums.lisp)
# leaf functions as one unit (src/isel/fnprove.lisp): A64 functions' effects from the description, proved
# equal to declared meanings over AAPCS64's registers, or refuted with a counterexample, or refused
xspe_eval_test(isel_fnprove ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/fnprove.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fnprove.lisp)
# PowerPC leaf functions as one unit (src/isel/fnprove.lisp): the return through LR, a conditional return, the CR
# written by fields and whole, and ppc64-elf's and ppc32-eabi's kept CR2-CR4, F14-F31 and V20-V31
xspe_eval_test(isel_fnprove_ppc ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/fnprove.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fnppc.lisp)
# proved A64 loops taken as plans, the hooks' :inline forms (src/isel/fnprove.lisp, FN-PLAN): a fill and a copy with
# its guard; no plan for a refuted meaning, a loop with no :passes, a function that returns a value
xspe_eval_test(isel_fnplan ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/fnprove.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fnplan.lisp)
# the e-graph (src/isel/egraph.lisp): every axiom proved by SAT, saturation,
# and PPU plans tiled over its classes against the tree cover's
set(isel_ppcx86_lisp ${XSPE_CORE} ${XSPE_PPC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${isel_ppu_start} ${XSPE_ISEL_PPCX86})
xspe_eval_test(isel_egraph ${isel_ppcx86_lisp} ${isel_ppu_plans} ${CMAKE_CURRENT_LIST_DIR}/egraph.lisp)
xspe_eval_test(isel_prove_multi ${isel_ppcx86_lisp} ${isel_ppu_plans} ${CMAKE_CURRENT_LIST_DIR}/prove_multi.lisp)
set_property(TEST isel_egraph isel_prove_multi APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
# architectural (undefined w) refinement soundness and PPU divw/mffs SAT proofs (#2439)
add_test(NAME isel_undef_refine
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_undef_refine.rsp --eval ${xspe_ctil_cache_args}
        ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/undef_refine.lisp)
set_tests_properties(isel_undef_refine PROPERTIES PASS_REGULAR_EXPRESSION "undef_refine: PASS")
# CEGIS (src/isel/synth.lisp, ppcx86s.lisp): programs for what the covers
# leave to the interpreter, each proved
xspe_eval_test(isel_synth ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/synth.lisp)
# the evaluator's C versions of the e-graph's functions (ctil's src/egraph.c) against the Lisp
# the run-time RVSDG's store (src/isel/grv.lisp): hash-consing, folding, dead nodes, uniformity
xspe_eval_test(isel_grv ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${CMAKE_CURRENT_LIST_DIR}/grv.lisp)
# shared grv backend pass helpers (src/isel/grvpass.lisp): nested alias compression, theta cycle/predicate checks, gamma predicates
xspe_eval_test(isel_grvpass ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${CMAKE_CURRENT_LIST_DIR}/grvpass.lisp)
# random graphs through that pass: grvrun gives the same before it and after it
xspe_eval_test(isel_grvfuzz ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${CMAKE_CURRENT_LIST_DIR}/grvfuzz.lisp)
# grvrules prover (src/isel/grvrules.lisp): nested UB stripping, rule proof checks, counterexample refutation, float contraction legality
xspe_eval_test(isel_grvrules ${XSPE_CORE} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${CMAKE_CURRENT_LIST_DIR}/grvrules.lisp)
# grv's expansions (src/isel/grvexp.lisp): each against its kind's fold, on special and random operands; fsqrt's and
# frsq's also expanded in a graph as a back end does and run on lanes by grvrun.lisp
xspe_eval_test(isel_grvexp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${CMAKE_CURRENT_LIST_DIR}/grvexp.lisp)
xspe_eval_test(isel_grvexp_elem ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${CMAKE_CURRENT_LIST_DIR}/grvexp_elem.lisp)
# the float model (src/isel/fmodel*.lisp, docs/float.md): FP contraction's rules in the unsafe build only, each
# model whatever XSPE_FLOAT_MODEL the build takes
xspe_eval_test(isel_grvfm_exact ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_FMODEL_EXACT}
    ${PROJECT_SOURCE_DIR}/src/core/grv.lisp ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp ${CMAKE_CURRENT_LIST_DIR}/grvfmodel.lisp)
xspe_eval_test(isel_grvfm_unsafe ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_FMODEL_UNSAFE}
    ${PROJECT_SOURCE_DIR}/src/core/grv.lisp ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp ${CMAKE_CURRENT_LIST_DIR}/grvfmodel.lisp)
# a graphics graph on eight lanes by its kinds' meanings (src/isel/grvrun.lisp), the CPU back end's reference
xspe_eval_test(isel_grvrun ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${CMAKE_CURRENT_LIST_DIR}/grvrun.lisp)
# the work of a program counted while grvrun.lisp runs it (src/core/grvwork.lisp): loops, waves, what a block shares
xspe_eval_test(isel_grvwork ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_CORE_GRVWORK} ${CMAKE_CURRENT_LIST_DIR}/grvwork.lisp)
# grv's SPIR-V back end (src/isel/grvspv.lisp): its plans proved as a kit's build makes them (cmake/grvspv.lisp, the
# target grvspv_plans), tests/isel/grvspvk.lisp's graphs of integers, regions, memory and floats compiled, each
# module checked by spirv-val; isel_grvspv_gpu runs them on the Vulkan device (lavapipe's, by VK_ICD_FILENAMES)
# against grvrun.lisp's reference, bit for bit (gpurun.c); lower_grvspv the back end lowered to C, the same modules.
# Each in the exact float model whatever XSPE_FLOAT_MODEL the build takes; isel_grvspv_unsafe the unsafe model's
# plans and modules, its approximate forms counted (not run: they are no equality)
foreach(model exact unsafe)
    string(TOUPPER ${model} m)
    set(grvspv_grv_${model} ${XSPE_ISEL_FMODEL_${m}} ${PROJECT_SOURCE_DIR}/src/core/grv.lisp
        ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp ${PROJECT_SOURCE_DIR}/src/core/grvpass.lisp)
    set(grvspv_plans_${model} ${CMAKE_CURRENT_BINARY_DIR}/grvspvpl_${model}.lisp)
    set(grvspv_plans_in_${model} ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_${model}}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp)
    add_custom_command(OUTPUT ${grvspv_plans_${model}}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvspv_plans_in_${model}}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp -DOUT=${grvspv_plans_${model}}
            ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${grvspv_plans_in_${model}} ${PROJECT_SOURCE_DIR}/cmake/grvspv.lisp
            ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "isel: grv's plans on SPIR-V, the ${model} float model (the tests')"
        VERBATIM)
    set(grvspv_in_${model} ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_${model}}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_${model}}
        ${CMAKE_CURRENT_LIST_DIR}/grvspvk.lisp ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp)
endforeach()
add_custom_target(grvspv_plans ALL DEPENDS ${grvspv_plans_exact} ${grvspv_plans_unsafe})
# SPU 32-bit lane maps -> core:grv -> SPIR-V (src/isel/spugrv.lisp + src/isel/grvspv.lisp)
set(spugrv_grv ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvspv_plans_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${XSPE_ISEL_SPUGRV})
xspe_eval_test(isel_spu ${XSPE_CORE} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${spugrv_grv} ${CMAKE_CURRENT_LIST_DIR}/spu.lisp)
xspe_eval_test(isel_tile ${XSPE_CORE} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${spugrv_grv} ${CMAKE_CURRENT_LIST_DIR}/tile.lisp)
xspe_eval_test(isel_prove ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${spugrv_grv} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${isel_ppu_plans} ${CMAKE_CURRENT_LIST_DIR}/prove.lisp)
set_property(TEST isel_prove APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
foreach(model exact unsafe)
    set(t isel_grvspv)
    if(model STREQUAL "unsafe")
        set(t isel_grvspv_unsafe)
    endif()
    add_test(NAME ${t}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/${t}.rsp
            -DVAL=${XSPE_SPIRV_VAL} -DPLANS=${grvspv_plans_${model}} "-DINPUT=${grvspv_in_${model}}"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/${t} -DEXPECTED=${XSPE_GOLDEN_DIR}/${t}.out
            -DACCEPT=${XSPE_ACCEPT} -DBIN=${PROJECT_BINARY_DIR} -DSRC=${PROJECT_SOURCE_DIR}
            -P ${CMAKE_CURRENT_LIST_DIR}/grvspv.cmake)
    set_tests_properties(${t} PROPERTIES LABELS golden)
endforeach()
# grvspv Vertex and Fragment graphics stages: spirv-val --target-env vulkan1.2 + stage-refusal checks
set(grvspv_gfx_in ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact} ${CMAKE_CURRENT_LIST_DIR}/grvspv_gfx.lisp)
add_test(NAME isel_grvspv_gfx
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_gfx.rsp
        -DVAL=${XSPE_SPIRV_VAL} -DPLANS=${grvspv_plans_exact} "-DINPUT=${grvspv_gfx_in}"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvspv_gfx -DEXPECTED=${XSPE_GOLDEN_DIR}/isel_grvspv_gfx.out
        -DACCEPT=${XSPE_ACCEPT} -DBIN=${PROJECT_BINARY_DIR} -DSRC=${PROJECT_SOURCE_DIR}
        -P ${CMAKE_CURRENT_LIST_DIR}/grvspv.cmake)
set_tests_properties(isel_grvspv_gfx PROPERTIES LABELS golden)
# Compressed texture decoders (src/present/texdecg.lisp) through core:grv -> grvspv.lisp:
# all 24 cases validated by spirv-val, and run on lavapipe + hardware Vulkan with exact-diff/max_abs/PSNR/SSIM/dE metrics
set(grvspv_td_in ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact}
    ${XSPE_CORE_CODEC} ${PROJECT_SOURCE_DIR}/src/present/swpkg.lisp ${PROJECT_SOURCE_DIR}/src/present/sxcd.lisp
    ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp ${PROJECT_SOURCE_DIR}/src/present/sxgcd.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/texdeck.lisp ${PROJECT_SOURCE_DIR}/src/present/texdecg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grvspvtd.lisp)
add_test(NAME isel_grvspv_texdec
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_texdec.rsp
        -DVAL=${XSPE_SPIRV_VAL} "-DINPUT=${grvspv_td_in}"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvspv_texdec -P ${CMAKE_CURRENT_LIST_DIR}/grvspvtd.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    set(grvspv_td_lvp_icd "")
    foreach(d /usr/local/share/vulkan/icd.d /usr/share/vulkan/icd.d)
        if(NOT grvspv_td_lvp_icd AND EXISTS ${d}/lvp_icd.x86_64.json)
            set(grvspv_td_lvp_icd ${d}/lvp_icd.x86_64.json)
        endif()
    endforeach()
    if(grvspv_td_lvp_icd)
        add_test(NAME isel_grvspv_texdec_lvp
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_texdec_lvp.rsp
                ${XSPE_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DVAL=${XSPE_SPIRV_VAL}
                -DICD=${grvspv_td_lvp_icd} "-DINPUT=${grvspv_td_in}" -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/texdecrun.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvspv_texdec_lvp -P ${CMAKE_CURRENT_LIST_DIR}/grvspvtd.cmake)
        set_tests_properties(isel_grvspv_texdec_lvp PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
    endif()
    add_test(NAME isel_grvspv_texdec_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_texdec_gpu.rsp
            ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DVAL=${XSPE_SPIRV_VAL}
            "-DINPUT=${grvspv_td_in}" -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/texdecrun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvspv_texdec_gpu -P ${CMAKE_CURRENT_LIST_DIR}/grvspvtd.cmake)
    set_tests_properties(isel_grvspv_texdec_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# RSX programs -> core:grv -> SPIR-V (src/isel/rsxgrv.lisp + src/isel/grvspv.lisp)
set(rsxspv_grv_tail ${grvspv_grv_unsafe} ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_unsafe}
    ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp)
set(rsxspv_lisp_pinned ${XSPE_CORE} ${XSPE_RSX} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${rsxspv_grv_tail})
add_test(NAME isel_rsxspv_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_rsxspv_val.rsp -DVAL=${XSPE_SPIRV_VAL}
        "-DINPUT=${rsxspv_lisp_pinned};${PROJECT_SOURCE_DIR}/tests/isa/rsx/gameprogs.lisp;${CMAKE_CURRENT_LIST_DIR}/rsxval.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rsxval -DEXPECTED=${XSPE_GOLDEN_DIR}/isel_rsxspv_val.out
        -DACCEPT=${XSPE_ACCEPT} -DBIN=${PROJECT_BINARY_DIR} -DSRC=${PROJECT_SOURCE_DIR}
        -P ${CMAKE_CURRENT_LIST_DIR}/rsxval.cmake)
set_tests_properties(isel_rsxspv_val PROPERTIES LABELS golden)
xspe_lower_test(rsxspv ${rsxspv_lisp_pinned} ${PROJECT_SOURCE_DIR}/tests/isa/rsx/gameprogs.lisp ${CMAKE_CURRENT_LIST_DIR}/rsxlow.lisp)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_rsxspv_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_rsxspv_gpu.rsp ${XSPE_VK_PINNED_CC_ARG}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${rsxspv_lisp_pinned};${CMAKE_CURRENT_LIST_DIR}/rsxgpu.lisp" -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rsxgpu -P ${CMAKE_CURRENT_LIST_DIR}/rsxgpu.cmake)
    set_tests_properties(isel_rsxspv_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# grv's DXIL back end (src/isel/grvdxil.lisp): proved DXIL plans + compute DXBC modules
foreach(model exact unsafe)
    string(TOUPPER ${model} m)
    set(grvdxil_plans_${model} ${CMAKE_CURRENT_BINARY_DIR}/grvdxilpl_${model}.lisp)
    set(grvdxil_plans_in_${model} ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL} ${grvspv_grv_${model}}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp)
    add_custom_command(OUTPUT ${grvdxil_plans_${model}}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvdxil_plans_in_${model}}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvdxil.lisp -DOUT=${grvdxil_plans_${model}}
            ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${grvdxil_plans_in_${model}} ${PROJECT_SOURCE_DIR}/cmake/grvdxil.lisp
            ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "isel: grv's plans on DXIL, the ${model} float model"
        VERBATIM)
    set(grvdxil_in_${model} ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL} ${grvspv_grv_${model}}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${grvdxil_plans_${model}}
        ${CMAKE_CURRENT_LIST_DIR}/grvdxil.lisp ${CMAKE_CURRENT_LIST_DIR}/grvspvk.lisp ${CMAKE_CURRENT_LIST_DIR}/grvdxil_run.lisp)
endforeach()
add_custom_target(grvdxil_plans ALL DEPENDS ${grvdxil_plans_exact} ${grvdxil_plans_unsafe})
find_program(XSPE_DXC_GRV dxc HINTS "$ENV{VULKAN_SDK}/Bin")
set(grvdxil_dxilval_target "")
set(grvdxil_dxil_dll "")
if(TARGET dxilval)
    set(grvdxil_dxilval_target $<TARGET_FILE:dxilval>)
    file(GLOB grvdxil_dxil_dlls "C:/Program Files (x86)/Windows Kits/10/bin/*/x64/dxil.dll")
    list(SORT grvdxil_dxil_dlls ORDER DESCENDING)
    if(grvdxil_dxil_dlls)
        list(GET grvdxil_dxil_dlls 0 grvdxil_dxil_dll)
    endif()
endif()
foreach(model exact unsafe)
    set(t isel_grvdxil)
    if(model STREQUAL "unsafe")
        set(t isel_grvdxil_unsafe)
    endif()
    add_test(NAME ${t}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/${t}.rsp
            -DDXC=${XSPE_DXC_GRV} -DDXILVAL=${grvdxil_dxilval_target} -DDXIL_DLL=${grvdxil_dxil_dll}
            -DPLANS=${grvdxil_plans_${model}} "-DINPUT=${grvdxil_in_${model}}"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/${t}
            -DEXPECTED=${XSPE_GOLDEN_DIR}/${t}.out -DACCEPT=${XSPE_ACCEPT}
            -P ${CMAKE_CURRENT_LIST_DIR}/grvdxil.cmake)
    set_tests_properties(${t} PROPERTIES LABELS golden)
endforeach()
if(WIN32 AND grvdxil_dxil_dll)
    add_executable(d3d12run ${CMAKE_CURRENT_LIST_DIR}/d3d12run.c)
    set(grvdxil_gpu_in ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL} ${grvspv_grv_exact}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${grvdxil_plans_exact}
        ${CMAKE_CURRENT_LIST_DIR}/grvdxil.lisp ${CMAKE_CURRENT_LIST_DIR}/grvspvk.lisp ${CMAKE_CURRENT_LIST_DIR}/grvdxil_gpu.lisp)
    add_test(NAME isel_grvdxil_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvdxil_gpu.rsp
            -DD3D12RUN=$<TARGET_FILE:d3d12run> -DDXIL_DLL=${grvdxil_dxil_dll}
            "-DINPUT=${grvdxil_gpu_in}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/grvdxilgpu
            -P ${CMAKE_CURRENT_LIST_DIR}/grvdxilgpu.cmake)
    set_tests_properties(isel_grvdxil_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
set(grvdxil_gfx_in ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${grvdxil_plans_exact}
    ${CMAKE_CURRENT_LIST_DIR}/grvdxil_gfx.lisp)
add_test(NAME isel_grvdxil_gfx
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvdxil_gfx.rsp
        -DDXC=${XSPE_DXC_GRV} -DDXILVAL=${grvdxil_dxilval_target} -DDXIL_DLL=${grvdxil_dxil_dll}
        "-DINPUT=${grvdxil_gfx_in}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvdxil_gfx
        -P ${CMAKE_CURRENT_LIST_DIR}/grvdxilgfx.cmake)
set(grvdxil64_in ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${grvdxil_plans_exact}
    ${CMAKE_CURRENT_LIST_DIR}/grvdxil.lisp ${CMAKE_CURRENT_LIST_DIR}/grvspvk.lisp ${CMAKE_CURRENT_LIST_DIR}/grvdxil64.lisp)
add_test(NAME isel_grvdxil64
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvdxil64.rsp
        -DDXC=${XSPE_DXC_GRV} -DDXILVAL=${grvdxil_dxilval_target} -DDXIL_DLL=${grvdxil_dxil_dll}
        "-DINPUT=${grvdxil64_in}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvdxil64
        -P ${CMAKE_CURRENT_LIST_DIR}/grvdxil64.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_grvspv_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_gpu.rsp
            ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DVAL=${XSPE_SPIRV_VAL}
            -DPLANS=${grvspv_plans_exact} "-DINPUT=${grvspv_in_exact}" -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/grvspvgpu -P ${CMAKE_CURRENT_LIST_DIR}/grvspv.cmake)
    set_tests_properties(isel_grvspv_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
xspe_lower_test(grvspv ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact} ${CMAKE_CURRENT_LIST_DIR}/grvspvk.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grvspvl.lisp)
# 64-bit integer lowering and OpSRem-ban expansion in grvspv: spirv-val and GPU vs grvrun differential
set(grvspv64_in ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact}
    ${CMAKE_CURRENT_LIST_DIR}/grvspvk.lisp ${CMAKE_CURRENT_LIST_DIR}/grvspv.lisp)
# grvspv.lisp runs 32-bit cases at load time cleanly; grvspv64 runs its 64-bit cases right after on the same helpers
add_test(NAME isel_grvspv64
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv.rsp
        -DVAL=${XSPE_SPIRV_VAL} -DPLANS=${grvspv_plans_exact} "-DINPUT=${grvspv64_in};${CMAKE_CURRENT_LIST_DIR}/grvspv64.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvspv64 -DBIN=${PROJECT_BINARY_DIR} -DSRC=${PROJECT_SOURCE_DIR}
        -P ${CMAKE_CURRENT_LIST_DIR}/grvspv.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_grvspv64_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_gpu.rsp
            ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DVAL=${XSPE_SPIRV_VAL}
            -DPLANS=${grvspv_plans_exact} "-DINPUT=${grvspv64_in};${CMAKE_CURRENT_LIST_DIR}/grvspv64.lisp"
            -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/grvspv64gpu -P ${CMAKE_CURRENT_LIST_DIR}/grvspv.cmake)
    set_tests_properties(isel_grvspv64_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# Generalized flat-array cover-search batch UNIFY (src/core/grvcover.lisp): spirv-val + CPU/grvrun/GPU parity
set(grvcover_in ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/core/grvcover.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact})
list(REMOVE_DUPLICATES grvcover_in)
set(coverbatch_in ${grvcover_in}
    ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp)
list(REMOVE_DUPLICATES coverbatch_in)
add_test(NAME isel_coverbatch
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_coverbatch.rsp --eval ${xspe_ctil_cache_args}
        ${coverbatch_in} ${CMAKE_CURRENT_LIST_DIR}/coverbatch.lisp)
set_tests_properties(isel_coverbatch PROPERTIES RUN_SERIAL TRUE)
add_test(NAME isel_grvcover
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv.rsp
        -DVAL=${XSPE_SPIRV_VAL} -DPLANS=${grvspv_plans_exact} "-DINPUT=${grvcover_in};${CMAKE_CURRENT_LIST_DIR}/grvcover.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_grvcover -P ${CMAKE_CURRENT_LIST_DIR}/grvcover.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_grvcover_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_grvspv_gpu.rsp
            ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DVAL=${XSPE_SPIRV_VAL}
            -DPLANS=${grvspv_plans_exact} "-DINPUT=${grvcover_in};${CMAKE_CURRENT_LIST_DIR}/grvcover.lisp"
            -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/grvcovergpu -P ${CMAKE_CURRENT_LIST_DIR}/grvcover.cmake)
    set_tests_properties(isel_grvcover_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# Phase 1.5 PR 3 GPU dispatcher: calibrated gpuslot split, plancore +PLNK-GPU+, lower.c CTIL_GPU_FOR,
# and CPU==GPU cover parity (runs cleanly on both GPU and nogpu builds)
set(gpudispatch_core ${XSPE_CORE})
list(REMOVE_ITEM gpudispatch_core ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp
    ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp ${PROJECT_SOURCE_DIR}/src/core/contend.lisp)
set(gpudispatch_model
    ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp)
set(gpudispatch_in ${gpudispatch_core}
    ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp
    ${gpudispatch_model} ${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp
    ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/core/grvcover.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact}
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/plancore.lisp ${CMAKE_CURRENT_LIST_DIR}/gpudispatch.lisp)
list(REMOVE_DUPLICATES gpudispatch_in)
add_test(NAME isel_gpudispatch
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
        -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_gpudispatch.rsp
        "-DCORE=${gpudispatch_core}" "-DMODEL=${gpudispatch_model}"
        "-DPOOL=${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp"
        "-DISEL_PKG=${PROJECT_SOURCE_DIR}/src/isel/package.lisp"
        "-DPLANCORE=${PROJECT_SOURCE_DIR}/tools/ctil/src/plancore.lisp"
        "-DINPUT=${gpudispatch_in}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_gpudispatch
        -P ${CMAKE_CURRENT_LIST_DIR}/gpudispatch.cmake)
set_tests_properties(isel_gpudispatch PROPERTIES RUN_SERIAL TRUE)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_gpudispatch_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
            -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_gpudispatch_gpu.rsp
            ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DGPU_BACKENDS=${XSPE_CTIL_GPU_BACKENDS}
            "-DCORE=${gpudispatch_core}" "-DMODEL=${gpudispatch_model}"
            "-DPOOL=${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp"
            "-DISEL_PKG=${PROJECT_SOURCE_DIR}/src/isel/package.lisp"
            "-DPLANCORE=${PROJECT_SOURCE_DIR}/tools/ctil/src/plancore.lisp"
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
            -DPLATRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/${XSPE_PLATFORM}
            -DVKRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/vulkan
            -DBTIL=${PROJECT_SOURCE_DIR}/tools/btil/src
            -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpudispatch_run.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_gpudispatch_gpu
            -P ${CMAKE_CURRENT_LIST_DIR}/gpudispatch_gpu.cmake)
    set_tests_properties(isel_gpudispatch_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # the engines' own loops as GPU kernels, their calls inlined (tools/btil/src/kern.inc): holecore's hole fits
    # and STOKE's chains, each search on the CPU and on the GPU, the answers compared bit for bit
    add_test(NAME isel_gpukern
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
            -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_gpukern.rsp
            ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB} -DGPU_BACKENDS=${XSPE_CTIL_GPU_BACKENDS}
            "-DINPUT=${gpudispatch_core};${gpudispatch_model};${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp;${PROJECT_SOURCE_DIR}/src/isel/package.lisp;${PROJECT_SOURCE_DIR}/tools/ctil/src/plancore.lisp;${PROJECT_SOURCE_DIR}/src/isel/holecore.lisp;${PROJECT_SOURCE_DIR}/src/isel/stokecore.lisp;${CMAKE_CURRENT_LIST_DIR}/gpukern.lisp"
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
            -DPLATRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/${XSPE_PLATFORM}
            -DVKRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/vulkan
            -DBTIL=${PROJECT_SOURCE_DIR}/tools/btil/src
            -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpukern_run.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_gpukern
            -P ${CMAKE_CURRENT_LIST_DIR}/gpukern.cmake)
    set_tests_properties(isel_gpukern PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    # a wait that never ends, on lavapipe alone (tests/isel/gpuwait.cmake)
    if(UNIX)
        add_test(NAME isel_gpuwait
            COMMAND ${CMAKE_COMMAND} ${xspe_test_caches} ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common -DVKRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/vulkan
                -DBTIL=${PROJECT_SOURCE_DIR}/tools/btil/src -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpuwait_run.c
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_gpuwait -P ${CMAKE_CURRENT_LIST_DIR}/gpuwait.cmake)
        set_tests_properties(isel_gpuwait PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " TIMEOUT 120)
    endif()
    # a calibration of ctil's GPU plans (tests/isel/gpucal.cmake): the slots' probes and the kernels of gpukern's
    # searches each timed on each slot; the test checks the kernels are there and that ctil --gpu-cal plans alike
    # twice (no run cache: two lowerings that run), STOKE's chains priced by their kernel. The target ctil_gpucal writes the build's calibration,
    # tools/ctil/gpucal.txt, for -DXSPE_CTIL_GPU_CAL (run it on a quiet machine: lock.sh measure)
    set(gpucal_input ${gpudispatch_core} ${gpudispatch_model} ${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/plancore.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/holecore.lisp ${PROJECT_SOURCE_DIR}/src/isel/stokecore.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gpukern.lisp)
    string(REPLACE ";" "\\;" gpucal_input "${gpucal_input}")
    string(REPLACE ";" "\\;" gpucal_step_input "${isel_ppcx86_lisp}")
    set(gpucal_args -DCTIL=$<TARGET_FILE:ctil> -DGPU_BACKENDS=${XSPE_CTIL_GPU_BACKENDS} ${XSPE_VK_PINNED_CC_ARG} -DVKINC=${XSPE_VULKAN_INCLUDE}
        -DVKLIB=${XSPE_VULKAN_LIB} "-DINPUT=${gpucal_input}" "-DSTEP_INPUT=${gpucal_step_input}"
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common
        -DPLATRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/${XSPE_PLATFORM}
        -DVKRES=${PROJECT_SOURCE_DIR}/tools/ctil/resolute/vulkan
        -DBTIL=${PROJECT_SOURCE_DIR}/tools/btil/src
        -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpukern_run.c)
    add_test(NAME isel_gpucal
        COMMAND ${CMAKE_COMMAND} ${gpucal_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_gpucal.rsp ${xspe_test_caches}
            -DRUN_CACHE=OFF -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_gpucal/gpucal.txt -DWORK=${CMAKE_CURRENT_BINARY_DIR}/isel_gpucal/work
            -DCHECK=1 -P ${CMAKE_CURRENT_LIST_DIR}/gpucal.cmake)
    set_tests_properties(isel_gpucal PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
    add_custom_target(ctil_gpucal
        COMMAND ${CMAKE_COMMAND} ${gpucal_args} -DOUT=${PROJECT_BINARY_DIR}/tools/ctil/gpucal.txt
            -DWORK=${PROJECT_BINARY_DIR}/tools/ctil/gpucal -P ${CMAKE_CURRENT_LIST_DIR}/gpucal.cmake
        DEPENDS ctil isel_x86_tiles
        COMMENT "ctil: this machine's GPU calibration, tools/ctil/gpucal.txt (for -DXSPE_CTIL_GPU_CAL)"
        VERBATIM)
endif()
# 64-bit integer and IEEE binary64 float kinds in grv: folding, rules, f64 expansions, and 8-lane grvrun compute
xspe_eval_test(isel_grv64 ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${CMAKE_CURRENT_LIST_DIR}/grv64.lisp)
# a rule's body in whole numbers as steps on 32 bits (src/core/bodysteps.lisp, bodyplan.lisp; XSPE_CORE does not have them): each row of its tables proved, rows made
# wrong refuted, and bodies of the tree planned on grv's kinds, their steps proved equal to them on all of their ranges
xspe_eval_test(isel_grvbody ${XSPE_CORE} ${XSPE_PICA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/core/bodysteps.lisp ${PROJECT_SOURCE_DIR}/src/core/bodyplan.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/grvbody.lisp)
# a pixel's instructions as grv nodes (src/core/bodycut.lisp, grvpixel.lisp): the graph (GRVRUN-WAVE) against the executor made
# from the same bodies, on random programs, registers and memories; the bodies that are refused
xspe_eval_test(isel_grvpixel ${XSPE_CORE} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bodysteps.lisp ${PROJECT_SOURCE_DIR}/src/core/bodyplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bodycut.lisp ${PROJECT_SOURCE_DIR}/src/core/pixelcuts.lisp ${PROJECT_SOURCE_DIR}/src/core/grvpixel.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/grvpixel.lisp)
# the same instructions as loops over a line of pixels, the processor's code (src/core/pixelloops.lisp), against the executor: random
# programs on lines of random pixels; what is refused; and as C, whose loops are vectors
set(isel_pixelloops ${XSPE_CORE} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/core/bodysteps.lisp ${PROJECT_SOURCE_DIR}/src/core/bodyplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/bodycut.lisp ${PROJECT_SOURCE_DIR}/src/core/pixelcuts.lisp ${PROJECT_SOURCE_DIR}/src/core/pixelloops.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixelloops.lisp)
xspe_eval_test(isel_pixelloops ${isel_pixelloops} ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(isel_pixelloops ${isel_pixelloops})
# rules drawn from the grammar of a pixel's rules, by the loops against the executor: 60 evaluated, 240 others lowered, 6 written out in both
list(REMOVE_ITEM isel_pixelloops ${CMAKE_CURRENT_LIST_DIR}/pixelloops.lisp)
xspe_eval_test(isel_looprules ${isel_pixelloops} ${CMAKE_CURRENT_LIST_DIR}/looprules.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(isel_looprules ${isel_pixelloops} ${CMAKE_CURRENT_LIST_DIR}/looprulesmany.lisp ${CMAKE_CURRENT_LIST_DIR}/looprules.lisp)
# whole numbers held in floats, for a host without integers (src/core/grvwhole.lisp; XSPE_CORE does not have it): random graphs,
# each number against its float by GRVRUN, and the cases at the limit
xspe_eval_test(isel_grvwhole ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/core/grvwhole.lisp ${CMAKE_CURRENT_LIST_DIR}/grvwhole.lisp)
xspe_lower_run(isel_grvwhole_div isel_grvwhole_div ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/grvwholediv.lisp NO_ECL)
# RSX fragment programs as grv graphs (src/isel/rsxgrv.lisp): FP-RUN against GRVRUN bit for bit, on random and
# structured programs; the cover's identities proved
xspe_eval_test(isel_rsxgrv ${XSPE_CORE} ${XSPE_RSX} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp ${CMAKE_CURRENT_LIST_DIR}/rsxgrv.lisp)
# The RSX as a host: every tile of its two programs (src/isel/rsxfp.lisp) run by FP-RUN and VP-RUN
xspe_eval_test(isel_rsxfp_tiles ${XSPE_CORE} ${XSPE_RSX} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxfp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rsxfptiles.lisp)
# grv on the RSX (src/isel/grvrsx.lisp): its plans on the vertex program's forms (src/isel/grvrules.lisp, proved by SAT),
# written once a build as a kit's would be; vertex programs through grv and back, both run by VP-RUN
set(grvrsx_plans ${CMAKE_CURRENT_BINARY_DIR}/grvrsxpl.lisp)
set(grvrsx_plans_in ${XSPE_CORE} ${XSPE_RSX} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxfp.lisp)
add_custom_command(OUTPUT ${grvrsx_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvrsx_plans_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvrsx.lisp -DOUT=${grvrsx_plans} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${grvrsx_plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvrsx.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    COMMENT "isel: grv's plans on the RSX's vertex program"
    VERBATIM)
add_custom_target(grvrsx_plans ALL DEPENDS ${grvrsx_plans})
xspe_lower_run(isel_grvrsx_vp isel_grvrsx_vp ${XSPE_CORE} ${XSPE_RSX} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxfp.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrsx.lisp
    ${grvrsx_plans} ${CMAKE_CURRENT_LIST_DIR}/grvrsx.lisp NO_ECL)
# the same for fragment programs, FP-RUN as their judge
xspe_lower_run(isel_grvrsx_fp isel_grvrsx_fp ${XSPE_CORE} ${XSPE_RSX} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp ${PROJECT_SOURCE_DIR}/src/isel/rsxfp.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrsx.lisp
    ${grvrsx_plans} ${CMAKE_CURRENT_LIST_DIR}/grvrsxfp.lisp NO_ECL)
# NV4097_SET_SHADER_PACKER linear-to-sRGB fragment output (isa.rsx, rsxgrv, grvspv)
xspe_eval_test(isel_rsxsrgb ${rsxspv_lisp_pinned} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rsxsrgb.lisp)
# a depth texture read as colour bytes: the 24 bits of the depth, 1.0 all ones
xspe_eval_test(isel_rsxdepthtex ${rsxspv_lisp_pinned} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rsxdepthtex.lisp)
# the CPU back end (src/isel/grvx64.lisp) lowered with the build's own x86 selection and run: its AVX2 code
# node by node against GRV-FOLD, and graphs with regions against grvrun.lisp; its plans proved as a kit's are
# (cmake/grvx64.lisp), made by the target grvx64_plans
if(XSPE_ISEL_X86 AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(amd64|AMD64|x86_64)$")
    # the build's x86 files without the system level of 64-bit mode (x86-sys, the Q35 PC: src/isa/x86/ia32/long.lisp,
    # i386's package): the plans and the test run flat code, and sysforms.lisp's X86-SYS of no system level stands
    set(grvx64_x86 ${XSPE_X86_BUILD})
    list(FILTER grvx64_x86 EXCLUDE REGEX "/ia32/long\\.lisp$")
    set(grvx64_test_plans ${CMAKE_CURRENT_BINARY_DIR}/grvx64pl.lisp)
    set(grvx64_test_plans_in ${XSPE_CORE} ${grvx64_x86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_GRV}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/x86lanes.lisp)
    add_custom_command(OUTPUT ${grvx64_test_plans}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvx64_test_plans_in}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvx64.lisp -DOUT=${grvx64_test_plans}
            ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${grvx64_test_plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvx64.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "isel: grv's plans on AVX2's lanes (the test's)"
        VERBATIM)
    set(grvx64_unsafe_plans ${CMAKE_CURRENT_BINARY_DIR}/grvx64pl_unsafe.lisp)
    set(grvx64_grv_unsafe ${XSPE_ISEL_FMODEL_UNSAFE}
        ${PROJECT_SOURCE_DIR}/src/core/grv.lisp
        ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp
        ${PROJECT_SOURCE_DIR}/src/core/grvpass.lisp)
    set(grvx64_unsafe_plans_in ${XSPE_CORE} ${grvx64_x86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${grvx64_grv_unsafe}
        ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/x86lanes.lisp)
    add_custom_command(OUTPUT ${grvx64_unsafe_plans}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvx64_unsafe_plans_in}"
            -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvx64.lisp -DOUT=${grvx64_unsafe_plans}
            ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        DEPENDS ctil ${grvx64_unsafe_plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvx64.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        COMMENT "isel: grv's unsafe-float plans on AVX2's lanes (the test's)"
        VERBATIM)
    add_custom_target(grvx64_plans ALL DEPENDS ${grvx64_test_plans} ${grvx64_unsafe_plans})
    # the kinds a level calls out differ (no FMA or F16C below x86-64-v3): a level's own golden where it has one
    set(grvx64_golden ${XSPE_GOLDEN_DIR}/isel_grvx64.out)
    if(EXISTS ${XSPE_GOLDEN_DIR}/isel_grvx64.${XSPE_CPU_LEVEL}.out)
        set(grvx64_golden ${XSPE_GOLDEN_DIR}/isel_grvx64.${XSPE_CPU_LEVEL}.out)
    endif()
    xspe_lower_run(isel_grvx64 isel_grvx64 GOLDEN ${grvx64_golden} ${XSPE_CORE} ${grvx64_x86} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
        ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvx64.lisp ${grvx64_test_plans}
        ${CMAKE_CURRENT_LIST_DIR}/grvx64.lisp NO_ECL)
    set(grvx64_unsafe_golden ${XSPE_GOLDEN_DIR}/isel_grvx64_unsafe.out)
    if(EXISTS ${XSPE_GOLDEN_DIR}/isel_grvx64_unsafe.${XSPE_CPU_LEVEL}.out)
        set(grvx64_unsafe_golden ${XSPE_GOLDEN_DIR}/isel_grvx64_unsafe.${XSPE_CPU_LEVEL}.out)
    endif()
    xspe_lower_run(isel_grvx64_unsafe isel_grvx64_unsafe GOLDEN ${grvx64_unsafe_golden} ${XSPE_CORE} ${grvx64_x86} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
        ${grvx64_grv_unsafe} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvx64.lisp ${grvx64_unsafe_plans}
        ${CMAKE_CURRENT_LIST_DIR}/grvx64unsafe.lisp NO_ECL)
    xspe_eval_test(isel_grvx64_bounds ${XSPE_CORE} ${grvx64_x86} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp
        ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvx64.lisp ${grvx64_test_plans}
        ${CMAKE_CURRENT_LIST_DIR}/grvx64bounds.lisp)
    # RSX vertex programs as graphs (src/isel/rsxgrv.lisp) through the CPU back end, eight lanes a call, against
    # VP-RUN word for word: operations, address registers, random programs, loops, calls, the stack, the limit.
    # Oversized flow/random-flow graphs refuse with code size (reason 3); per-level golden when a level differs.
    set(rsxgrv_vp_golden ${XSPE_GOLDEN_DIR}/isel_rsxgrv_vp.out)
    if(EXISTS ${XSPE_GOLDEN_DIR}/isel_rsxgrv_vp.${XSPE_CPU_LEVEL}.out)
        set(rsxgrv_vp_golden ${XSPE_GOLDEN_DIR}/isel_rsxgrv_vp.${XSPE_CPU_LEVEL}.out)
    endif()
    xspe_lower_run(isel_rsxgrv_vp isel_rsxgrv_vp GOLDEN ${rsxgrv_vp_golden} ${XSPE_CORE} ${XSPE_X86_BUILD} ${XSPE_RSX} ${XSPE_ISEL_CORE}
        ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/x86class.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvx64.lisp ${grvx64_test_plans} ${PROJECT_SOURCE_DIR}/src/isel/rsxgrv.lisp
        ${CMAKE_CURRENT_LIST_DIR}/rsxgrvx64.lisp NO_ECL)
endif()
# its cost a node, lowered (not a ctest): build the target grv_bench, run build/tests/grv_bench
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/grv_bench.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/grv_bench.c --prefix ${XSPE_PREFIX} -R unix ${XSPE_CORE}
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${CMAKE_CURRENT_LIST_DIR}/grvbench.lisp
    DEPENDS ctil ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
        ${CMAKE_CURRENT_LIST_DIR}/grvbench.lisp
    COMMENT "the grv bench's C")
set(grv_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
add_executable(grv_bench EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/grv_bench.c ${grv_rt}/unix/unix.c
    ${grv_rt}/unix/media.c ${grv_rt}/unix/oss.c)
target_include_directories(grv_bench PRIVATE ${grv_rt}/common ${grv_rt}/unix)
target_compile_definitions(grv_bench PRIVATE CTIL_PREFIX=${XSPE_PREFIX})
target_compile_options(grv_bench PRIVATE -w -O2)
target_link_libraries(grv_bench PRIVATE m pthread)
# WORKER-MAP has no per-item clock on Win32.
if(NOT WIN32)
    # the hook's declaim goes in after the package it names
    set(effort_isel ${XSPE_ISEL_CORE})
    list(FIND effort_isel ${PROJECT_SOURCE_DIR}/src/isel/package.lisp effort_at)
    if(effort_at LESS 0)
        message(FATAL_ERROR "isel_effort: XSPE_ISEL_CORE has no ${PROJECT_SOURCE_DIR}/src/isel/package.lisp")
    endif()
    math(EXPR effort_at "${effort_at} + 1")
    list(INSERT effort_isel ${effort_at} ${CMAKE_CURRENT_LIST_DIR}/efforthook.lisp)
    add_test(NAME isel_effort COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_effort.rsp --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${XSPE_X86} ${effort_isel} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/keyguest.lisp
        ${CMAKE_CURRENT_LIST_DIR}/effort.lisp)
    # the clock's message counts only after the budget cases: a search that passed the limit in them says it too
    set_tests_properties(isel_effort PROPERTIES TIMEOUT 120
        PASS_REGULAR_EXPRESSION "effort: the budget cases pass.*isel: add: the search ran past 5 s on this machine")
endif()
xspe_eval_test(isel_egnative ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/egnative.lisp)
# the prover's graph and solver (satcore.lisp) as ctil runs their lowered C, against their Lisp
xspe_eval_test(isel_satnative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/satnative.lisp)
# AIG fraiging (satfraig.lisp, satcore.lisp): C vs Lisp parity, soundness, invariance, and circuit collapse
xspe_eval_test(isel_satfraig ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/satfraig.lisp)
# the solver as instances on one graph (satcore.lisp): K at a time, interleaved, as one after the other
xspe_eval_test(isel_satinst ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/satinst.lisp)
# random questions to the solver, each answer and model held to the goal's truth table, which the solver has no part in
xspe_eval_test(isel_satrand ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/satrand.lisp)
# the flat e-graph (fegcore.lisp) as ctil runs its lowered C, against its Lisp
xspe_eval_test(isel_fegnative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/fegnative.lisp)
# the fusion cover (fusecore.lisp) and the light region tests (regcore.lisp) as ctil runs their lowered C, against
# their Lisp; and the checks of each against what they must answer
xspe_eval_test(isel_fusenative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/fusenative.lisp)
xspe_eval_test(isel_regnative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/regnative.lisp)
# the term bank, snippet DBs and constant-hole solvers (holecore.lisp) as ctil runs their lowered C, against
# their Lisp; and the checks of the C tests they replace
xspe_eval_test(isel_holenative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/holenative.lisp)
# MCA's analytic price (mcacore.lisp) as ctil runs its lowered C, against its Lisp; and prices worked by hand
xspe_eval_test(isel_mcanative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/mcanative.lisp)
# the cover's match batch (matchcore.lisp, tile.lisp's BATCH-MATCH) against UNIFY, as ctil runs its C and as Lisp
xspe_eval_test(isel_matchnative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/matchnative.lisp)
# STOKE's chains (stokecore.lisp) as ctil runs their lowered C, against their Lisp; and the checks of the C test
# they replace
xspe_eval_test(isel_stokenative ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/stokenative.lisp)
# STOKE's chains (src/isel/port.lisp, ISEL-STOKE-CHAINS): the tests' pin is there, a pin that is no count is an error
# naming it and the range, the option's default with no calibration or budget, and the solve against every count
# tried (isel_stokepin); searches in a WORKER-MAP, pinned and solved, with one calibration file: the same output with
# one worker and with four (isel_stokeworkers, isel_stokeworkers_w4, one golden)
xspe_eval_test(isel_stokepin ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/stokepin.lisp)
xspe_eval_test(isel_stokeworkers ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/stokeworkers.lisp)
ctil_golden(isel_stokeworkers_w4 --eval ${XSPE_GOLDEN_DIR}/isel_stokeworkers.out ${XSPE_CORE} ${XSPE_ISEL_CORE}
    ${CMAKE_CURRENT_LIST_DIR}/stokeworkers.lisp)
xspe_ctil_opts(TESTS isel_stokeworkers OPTS --workers 1 --gpu-cal ${CMAKE_CURRENT_LIST_DIR}/gpucal_fixture.txt)
xspe_ctil_opts(TESTS isel_stokeworkers_w4 OPTS --workers 4 --gpu-cal ${CMAKE_CURRENT_LIST_DIR}/gpucal_fixture.txt)
# live runtime %LOOP-PRICES and unpinned elastic STOKE chain scaling via runtime --gpu-cal (Phase 1.5 ruling 2(b))
add_test(NAME isel_stoke_elastic
    COMMAND $<TARGET_FILE:ctil> --gpu-cal ${CMAKE_CURRENT_LIST_DIR}/gpucal_fixture.txt --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/stoke_elastic.lisp)
set_tests_properties(isel_stoke_elastic PROPERTIES
    PASS_REGULAR_EXPRESSION "outside-pass default verified: 8")
# the store's failures named, each with its value: a width it cannot keep, a capacity reached
add_test(NAME isel_egwidth COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_egwidth.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${XSPE_ISEL_CORE}
    ${CMAKE_CURRENT_LIST_DIR}/egwidth.lisp)
set_tests_properties(isel_egwidth PROPERTIES
    PASS_REGULAR_EXPRESSION "e-graph: class [0-9]+ got a width bound of 1099511627784 bits[;] the store keeps 0 to 2\\^31 - 2")
add_test(NAME isel_egfull COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_egfull.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${XSPE_ISEL_CORE}
    ${CMAKE_CURRENT_LIST_DIR}/egfull.lisp)
set_tests_properties(isel_egfull PROPERTIES
    PASS_REGULAR_EXPRESSION "e-graph: the store holds 65536 merges of a round at most \\(\\+EG-TODO\\+, egcore.lisp\\)")
# x86 block/DAG MCA cost model (src/isel/mca.lisp, src/isel/x86.lisp)
xspe_eval_test(isel_mca ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/mca.lisp)
# flat e-graph, DAG fusion cover with demanded bits, and SAT-proved Ruler rule inference
xspe_eval_test(isel_feg ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/feg.lisp)
xspe_eval_test(isel_fuse ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/fuse.lisp)
xspe_eval_test(isel_rules ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/rules.lisp)
# prover extensions: modular polynomial identity mod 2^w (poly.lisp) & restoring udivrem (prove.lisp)
xspe_eval_test(isel_poly ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/poly.lisp)
# CEGIS with SAT holes, GF(2) affine solver, constant templates, and O(1) snippet DB (holecore.lisp)
xspe_eval_test(isel_holes ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/holes.lisp)
# affine holes over GF(2) (gf2.lisp): the elimination, sketches' holes, the x86-64 forms with affine holes on
# znver4's tiles (GFNI), lane maps as VGF2P8AFFINEQB, and A64's RBIT (vector) on x86-64, each plan proved
xspe_eval_test(isel_gf2 ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86} ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64X86} ${CMAKE_CURRENT_LIST_DIR}/gf2.lisp)
set_tests_properties(isel_gf2 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_gf2 OPTS --workers ${XSPE_CTIL_WORKERS})
# STOKE MCMC superoptimizer (stokecore.lisp's chains + CEGIS SAT)
xspe_eval_test(isel_stoke ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/stoke.lisp)
# Unified ported engines wired into isel plan search (PPU + SPU + CEGIS)
xspe_eval_test(isel_port ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${spugrv_grv} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${CMAKE_CURRENT_LIST_DIR}/port.lisp)
# Single-worker regression for boolean IF subterms under PORT-TRY-SUBTERM-SYNTH (#2549)
add_test(NAME isel_port_bool_if
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_port_bool_if.rsp
        --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${XSPE_ISEL_CORE}
        ${CMAKE_CURRENT_LIST_DIR}/port_bool_if.lisp)
set_tests_properties(isel_port_bool_if PROPERTIES PASS_REGULAR_EXPRESSION "port_bool_if ok")
xspe_ctil_opts(TESTS isel_port_bool_if OPTS --workers 1)
# Forward known-bits and block-level range/demanded-bit contracts (fuse.lisp)
xspe_eval_test(isel_fuse_known ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/fuse_known.lisp)
# disjoint-region and non-alias queries (regcore.lisp + region.lisp), for the load and store fusion of #329
xspe_eval_test(isel_region ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/region.lisp)
# register pressure in the DAG prices (fusecore.lisp, mca.lisp, x86.lisp), #329's step 1
xspe_eval_test(isel_mcaregs ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/mcaregs.lisp)
xspe_eval_test(isel_rolllanes ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/rolllanes.lisp)
xspe_eval_test(isel_pricesh ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/pricesh.lisp)
xspe_eval_test(isel_mcaports ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/mcaports.lisp)
# the tiles the build made once (tests/CMakeLists.txt) against the ones made here
xspe_eval_test(isel_x86tiles ${isel_x86_tiles_in} ${CMAKE_CURRENT_LIST_DIR}/x86tiles1.lisp ${isel_x86_tiles}
    ${CMAKE_CURRENT_LIST_DIR}/x86tiles2.lisp)
# the byte gathers of permute.lisp, read from the semantics of x86-64's and A64's tiles
xspe_eval_test(isel_permute ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles}
    ${XSPE_ISEL_A64} ${CMAKE_CURRENT_LIST_DIR}/permute.lisp)
# the scalar float tiles, and that a build CPU without AVX-512F has none of an EVEX form
xspe_eval_test(isel_x86scalar ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/x86scalar.lisp)
# X86-ALL-TILES kept as one list (the indices of the tiles are kept per list), its tiles by operation
xspe_eval_test(isel_x86alltiles ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/x86alltiles.lisp)
# X86-COST's kept answers against those computed now, the tables, the model, the forms and the tiles changed
xspe_eval_test(isel_x86costanswers ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/x86costanswers.lisp)
# PAIR-SEARCH through a search cache of its own: searched once, read back, nothing kept when OFF, plans that
# do not read back refused; each run searches, with no run cache (-DRUN_CACHE=OFF)
add_test(NAME isel_searchcache
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_searchcache.rsp "-DINPUT=${XSPE_CORE};${XSPE_ISEL_CORE};${CMAKE_CURRENT_LIST_DIR}/searchcache.lisp"
        -DTEST=${CMAKE_CURRENT_LIST_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/searchcache
        -P ${CMAKE_CURRENT_LIST_DIR}/searchcache.cmake)
# X86-TILE-OF by a table per tile list against the search of the lists, a list made again
xspe_eval_test(isel_x86tileof ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/x86tileof.lisp)
# RDTSC implicit-pair tiles and SAT-proved MFTB -> RDTSC solver lowering
xspe_eval_test(isel_x86rdtsc ${isel_ppcx86_lisp} ${PROJECT_SOURCE_DIR}/src/sys/ps3/start.lisp ${CMAKE_CURRENT_LIST_DIR}/x86rdtsc.lisp)
# SAT-proved x86-64 plans for PPU fcmp, VMX float, rotate, shift, CR6 compare and element load/store
xspe_eval_test(isel_ppugaps ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/ppugaps.lisp)
set_tests_properties(isel_ppugaps PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_ppugaps OPTS --workers ${XSPE_CTIL_WORKERS})
# the price of a value in a lane of a wider x86 register: the forms proved for it, the build's costs
xspe_eval_test(isel_lanes ${isel_ppcx86_lisp} ${CMAKE_CURRENT_LIST_DIR}/lanes.lisp)
# a host's vector slots as regclass's file model (src/isel/slotmodel.lisp), and fixed placements solved on it
xspe_eval_test(isel_slotmodel ${isel_ppcx86_lisp} ${XSPE_A64_EL0} ${PROJECT_SOURCE_DIR}/src/isel/regclass.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/slotmodel.lisp ${CMAKE_CURRENT_LIST_DIR}/slotmodel.lisp)
# MIPS -> MIPS: the R5900 as its own host and as the R3000A's (src/isel/mips.lisp,
# mipsmips.lisp), every covering against the guest instruction on random inputs
# (not in a build whose machine maps MIPS memory, XSPE_MIPS_BUS: the loads and
# stores are then calls of its bus, src/isa/mips/bus.lisp, which no tile covers);
# then each pair's count of the instructions it covers, per instruction set (mipssets.lisp)
if(NOT XSPE_MIPS_BUS)
    xspe_eval_test(isel_mips ${XSPE_CORE} ${XSPE_MIPS} ${XSPE_ISEL_CORE} ${XSPE_ISEL_MIPS}
        ${CMAKE_CURRENT_LIST_DIR}/mipssets.lisp ${CMAKE_CURRENT_LIST_DIR}/mips.lisp)
    # MIPS host tiles derived from src/isa/mips DEFINSNs (src/isel/mips.lisp): semantic soundness and encode/decode round-trip
    xspe_eval_test(isel_mipstiles ${XSPE_CORE} ${XSPE_MIPS} ${XSPE_ISEL_CORE} ${XSPE_ISEL_MIPS}
        ${CMAKE_CURRENT_LIST_DIR}/mipstiles.lisp)
    # R3000A -> IA-32 (src/isel/i386.lisp, mipsi386.lisp): each model's tiles, priced by its cost model (i486:
    # intel486, i586: p5, i686: p6); every covering sampled and proved; the forms of the plans, each in the
    # model. Then the host map (:xor k) of the build model: the XOR in the access plans
    set(xspe_i386_cost_i486 i486)
    set(xspe_i386_cost_i586 p5)
    set(xspe_i386_cost_i686 p6)
    foreach(m i486 i586 i686)
        i386_files(f ${m} ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
        set(mipsi386_${m} ${XSPE_CORE} ${XSPE_MIPS} ${f} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/${xspe_i386_cost_${m}}.lisp
            ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386}
            ${CMAKE_CURRENT_LIST_DIR}/mipsi386h.lisp)
        xspe_eval_test(isel_mipsi386_${m} ${mipsi386_${m}} ${CMAKE_CURRENT_LIST_DIR}/mipssets.lisp
            ${CMAKE_CURRENT_LIST_DIR}/mipsi386.lisp)
    endforeach()
    list(REMOVE_ITEM mipsi386_i686 ${XSPE_CORE})
    xspe_eval_test(isel_mipsi386_xor ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/x86/map-xor.lisp ${mipsi386_i686}
        ${CMAKE_CURRENT_LIST_DIR}/mipsi386x.lisp)
endif()
# VR4300 -> IA-32 (i486), an HLE build's (tests/isa/mips/vrhle.lisp): a 64-bit register as two halves of 32
# bits, "high = the sign of low" where proved (mipsi386.lisp); every plan proved. The VR4300 alone, without
# a machine's bus, in any build
xspe_mips_files(isel_vr vr4300 OFF)
i386_files(isel_vr_i386 i486 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
xspe_eval_test(isel_vr4300i386 ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_vr} ${isel_vr_i386}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386} ${CMAKE_CURRENT_LIST_DIR}/vr4300i386.lisp)
# VR4300 -> IA-32 (i486) through autopair.lisp (GUEST-PLANS), no pair file: each instruction searched,
# sampled and proved, a 64-bit register as two 32-bit halves (the generic front's split); the coverage
xspe_eval_test(isel_vr4300i486auto ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_vr} ${isel_vr_i386}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${CMAKE_CURRENT_LIST_DIR}/vr4300i486au.lisp)
set_tests_properties(isel_vr4300i486auto PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_vr4300i486auto OPTS --workers ${XSPE_CTIL_WORKERS})
# RV64 -> IA-32 (i486) the same way: a second guest wider than its host, split by the same generic front
xspe_eval_test(isel_rv64i486auto ${XSPE_CORE} ${XSPE_RV64} ${isel_vr_i386}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${CMAKE_CURRENT_LIST_DIR}/rv64i486au.lisp)
set_tests_properties(isel_rv64i486auto PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_rv64i486auto OPTS --workers ${XSPE_CTIL_WORKERS})
# PPU -> IA-32 (i686) Cell/PS3 32-bit NPC guest fact + 2x32 LR/CTR limbs (frontwide/autopair):
# self-checking unit assertions + unmasked verify-plans + sound prove-guest-wide-variant on PPU branch/SPR ops
i386_files(isel_ppu_i386 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
add_test(NAME isel_ppci386_addr_slots
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_ppci386_addr_slots.rsp
        --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp ${XSPE_PPC} ${isel_ppu_i386}
        ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p6.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386}
        ${XSPE_ISEL_PPCI386}
        ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/ppci386_addr_slots.lisp)
set_tests_properties(isel_ppci386_addr_slots PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS}
    PASS_REGULAR_EXPRESSION "ppci386_addr_slots ok")
xspe_ctil_opts(TESTS isel_ppci386_addr_slots OPTS --workers ${XSPE_CTIL_WORKERS})
# VR4300 -> IA-32 on a Pentium MMX (p5): each 64-bit value covered whole with the MMX class, proved and priced
# against the halves' plans (what the pair, with no 64-bit write yet, would gain)
i386_files(isel_vr_mmx i586 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/featmmx.lisp)
xspe_eval_test(isel_vr4300mmx ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_vr} ${isel_vr_mmx}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p5.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386} ${CMAKE_CURRENT_LIST_DIR}/vr4300mmx.lisp)
# VR4300 -> x86-64 (the tests' znver4 and every feature), an HLE build's: a guest register a host register
# (mipsx86.lisp); the branches' conditions and the loads from RDRAM a block holds; every plan proved
xspe_eval_test(isel_vr4300x86 ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_vr} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${CMAKE_CURRENT_LIST_DIR}/vr4300x86.lisp)
set_tests_properties(isel_vr4300x86 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_vr4300x86 OPTS --workers ${XSPE_CTIL_WORKERS})
# VR4300 -> A64 (el0 baseline), an HLE build's: a guest register a host register (guest-mips.lisp); the
# branches' conditions and the loads from RDRAM a block holds; every plan proved
xspe_eval_test(isel_vr4300a64 ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_vr} ${XSPE_A64_EL0}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64} ${XSPE_ISEL_MIPSA64} ${CMAKE_CURRENT_LIST_DIR}/vr4300a64.lisp)
set_tests_properties(isel_vr4300a64 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_vr4300a64 OPTS --workers ${XSPE_CTIL_WORKERS})
# R3000A -> x86-64 (the tests' znver4 and every feature), a PS1 build's: its loads through a machine's bus
# (src/isa/mips/bus.lisp's flat one), a guest register a host register's low half (mipsx86.lisp); the branches'
# conditions and the loads a block holds, their values in flight; every plan proved, each load's address error
# against the block's alignment test
xspe_mips_files(isel_r3k r3000a ON)
xspe_eval_test(isel_r3000ax86 ${XSPE_CORE} ${isel_r3k} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${CMAKE_CURRENT_LIST_DIR}/r3000ax86.lisp)
set_tests_properties(isel_r3000ax86 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_r3000ax86 OPTS --workers ${XSPE_CTIL_WORKERS})
# R3000A -> IA-32 (i486), a PS1 build's for the Windows 98 kit: the same plans in 32-bit registers
xspe_eval_test(isel_r3000ai386 ${XSPE_CORE} ${isel_r3k} ${isel_vr_i386}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386} ${CMAKE_CURRENT_LIST_DIR}/r3000ai386.lisp)
set_tests_properties(isel_r3000ai386 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_r3000ai386 OPTS --workers ${XSPE_CTIL_WORKERS})
# R3000A -> A64 with no pair file (src/isel/autopair.lisp): every instruction searched alone, sampled and proved on
# the A64 host's isel table; which have a proved plan, and each refusal's reason (the plans only: no recompiler yet)
xspe_eval_test(isel_r3ka64auto ${XSPE_CORE} ${isel_r3k} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_A64} ${CMAKE_CURRENT_LIST_DIR}/r3ka64au.lisp)
set_tests_properties(isel_r3ka64auto PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_r3ka64auto OPTS --workers ${XSPE_CTIL_WORKERS})
# R3000A -> the CDC 6600 and -> RV64 through the generic pair, no pair file: the hosts' width facts derived from
# their DEFREGS (src/isel/host.lisp, INSN-HOST), each plan proved (r3khost.lisp)
xspe_cdc60_files(isel_c60_6600 "cdc6600" ON)
xspe_eval_test(isel_r3kc60 ${XSPE_CORE} ${isel_r3k} ${isel_c60_6600} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/r3khost.lisp ${CMAKE_CURRENT_LIST_DIR}/r3kc60.lisp)
# the same instruction by instruction (GUEST-PLANS): a register write wrapped to the host's register width where
# the 64-bit wrap finds no cover (COVER-STRATEGY), each plan proved
xspe_eval_test(isel_r3kc60plans ${XSPE_CORE} ${isel_r3k} ${isel_c60_6600} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/r3kc60gp.lisp)
# the CDC adders' range rewrites (host-cdc.lisp) and the subtractions as adds (subadd.lisp): proved, refuted beyond their :widths
xspe_eval_test(isel_ocadd ${XSPE_CORE} ${isel_c60_6600} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/ocadd.lisp)
# the flag identities (flagarith.lisp) and the 6600's compare (host-cdc.lisp): Z, carries, overflows and compares, proved
xspe_eval_test(isel_ocflags ${XSPE_CORE} ${isel_c60_6600} ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60}
    ${CMAKE_CURRENT_LIST_DIR}/ocflags.lisp)
# universal block-level flag and register liveness analysis (src/isel/liveness.lisp): 6502, Z80, A64 and PPU
xspe_ppc_files(isel_live_ppc cell OFF)
xspe_eval_test(isel_liveness ${XSPE_CORE} ${isel_m65_l}
    ${PROJECT_SOURCE_DIR}/src/isa/z80/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/z80/state.lisp
    ${XSPE_A64_EL0} ${isel_live_ppc} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/liveness.lisp
    ${CMAKE_CURRENT_LIST_DIR}/liveness.lisp)
# multi-result host tile derivation (host.lisp / c60.lisp) and static guest pc support (guest.lisp / pair.lisp):
# CDC 6600 SA-* derived word loads/stores, PPU multi-write tiles, static pc, and 6502 -> CDC 6600 coverage
xspe_eval_test(isel_multiresult ${XSPE_CORE} ${isel_m65_l} ${isel_c60_6600} ${isel_live_ppc}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_C60} ${CMAKE_CURRENT_LIST_DIR}/multiresult.lisp)
xspe_eval_test(isel_r3krv64 ${XSPE_CORE} ${isel_r3k} ${XSPE_RV64} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${CMAKE_CURRENT_LIST_DIR}/r3khost.lisp ${CMAKE_CURRENT_LIST_DIR}/r3krv64.lisp)
# generic wide-value split (src/isel/split.lisp): limb geometry, SAT proofs for 64->2x32, 128->4x32 and 32->2x16,
# and host-neutral cross-ISA covering (VR4300 -> CDC 6600 and VR4300 -> R3000A) with no pair file
xspe_mips_files(isel_vr_r3k "vr4300;r3000a" OFF)
# MIPS leaf functions as one unit (src/isel/fnprove.lisp): the R3000A's delay slots, its load delay and its traps
# proved under the meaning's :assume, a loop each pass of which has both; the VR4300's leaves through its declared
# calls (DEFCALL); the R5900's and the Allegrex's leaves under their own ABIs; a jump in a delay slot and the R5900's
# branch-likely refused
xspe_mips_files(isel_fn_mips "vr4300;r3000a;r5900;allegrex" OFF)
xspe_eval_test(isel_fnprove_mips ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_fn_mips}
    ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/fnprove.lisp ${CMAKE_CURRENT_LIST_DIR}/fnmips.lisp)
xspe_eval_test(isel_split ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_vr_r3k} ${isel_c60_6600}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_MIPS} ${XSPE_ISEL_C60} ${CMAKE_CURRENT_LIST_DIR}/split.lisp)
# R3000A (flat memory) -> PPC64/PPU (Cell) through the generic pair, zero hand-authored tiles: PPC64 host
# facts (ABI, I-cache flush, derived tile SAT self-check), all 24/24 R3000A ALU + aligned stores, :base
# membase big-endian memory loads/stores (lbzx/lhbrx/lwbrx/stbx/sthbrx/stwbrx), all 8 conditional branches,
# and encoder round-trip verification (src/isel/ppc.lisp)
xspe_mips_files(isel_r3k_flat r3000a OFF)
xspe_ppc_files(isel_ppc_cell cell OFF)
xspe_eval_test(isel_r3kppc ${XSPE_CORE} ${isel_r3k_flat} ${isel_ppc_cell} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/isel/guest-mips.lisp ${XSPE_ISEL_PPC}
    ${CMAKE_CURRENT_LIST_DIR}/r3kppc.lisp)
# host-neutral :join split-register transfer costing (cell-ppu :lhs-stall-cycles vs split scalar)
xspe_mips_files(isel_r59_flat r5900 OFF)
add_test(NAME isel_join_xfer
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_join_xfer.rsp --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${isel_r59_flat} ${isel_ppc_cell} ${XSPE_X86} ${XSPE_ISEL_CORE}
        ${XSPE_ISEL_X86} ${XSPE_ISEL_PPC} ${CMAKE_CURRENT_LIST_DIR}/joinxfer.lisp)
set_tests_properties(isel_join_xfer PROPERTIES PASS_REGULAR_EXPRESSION "joinxfer: PASS")
# a guest's conditional branch on a host with no select (the PPU): its next pc as a flag and a mask
# (tests/isel/branchsel.lisp)
xspe_eval_test(isel_branchsel ${XSPE_CORE} ${XSPE_RV64} ${isel_ppc_cell} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${CMAKE_CURRENT_LIST_DIR}/branchsel.lisp)
# a host's own skip and compare-and-branch forms read as control forms, on a host made for the test
# (tests/isel/branchskip.lisp)
xspe_eval_test(isel_branchskip ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/branchskip.lisp)
# a host whose instructions write condition codes beside their result (DEFREGS :codes, src/isel/host.lisp): which
# are tiles, and a table whose tile reads a code that another clobbers, refused (exit 1)
xspe_eval_test(isel_hostcodes ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/hostcodes.lisp)
xspe_eval_test(isel_hostcodes_refused ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/hostcodes.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hostcodesbad.lisp)
# a host whose tiles take a constant only through a unify hook names one, or is refused: x86-64, A64, the PowerPC (and
# its table without the hook, which must be found), the Cell's vectors; IA-32 by itself, isel_hosthook_i386 below
# (tests/isel/hosthook.lisp)
xspe_eval_test(isel_hosthook ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_EL0} ${isel_ppc_cell} ${XSPE_SPU}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64} ${XSPE_ISEL_CELLVEC}
    ${CMAKE_CURRENT_LIST_DIR}/hosthook.lisp)
# a host's DEFREGS :join view in the cover: the UNIVAC 1219's A from AU and AL (tests/isel/joincover.lisp)
xspe_u1219_files(isel_u1219_l "u1219")
xspe_eval_test(isel_joincover ${XSPE_CORE} ${XSPE_X86} ${isel_u1219_l} ${XSPE_ISEL_CORE}
    ${CMAKE_CURRENT_LIST_DIR}/joincover.lisp)
# a guest register's bits above its width, read alike by the proof and the samples (tests/isel/junkbits.lisp)
xspe_eval_test(isel_junkbits ${XSPE_CORE} ${isel_r3k_flat} ${isel_ppc_cell} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/isel/guest-mips.lisp ${XSPE_ISEL_PPC}
    ${CMAKE_CURRENT_LIST_DIR}/junkbits.lisp)
# x86-64's AF (the carry out of bit 3) on the PPU: covered, and proved with x86 as the guest ISA
xspe_eval_test(isel_x86af ${XSPE_CORE} ${XSPE_X86} ${isel_ppc_cell} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${CMAKE_CURRENT_LIST_DIR}/x86af.lisp)
# x86-64 as a guest on the Cell: each write of each scalar register form covered on the PPU and proved
# (tests/isel/x86cell.lisp), so that a fix of a gap shows in the golden file
xspe_eval_test(isel_x86cell ${XSPE_CORE} ${XSPE_X86} ${isel_ppc_cell} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC} ${XSPE_ISEL_X86}
    ${CMAKE_CURRENT_LIST_DIR}/x86cell.lisp)
# Same-ISA newer-extension cost report (docs/plan.md): Core 2 guest (core2) -> Zen 5 host (znver5),
# comparing identity cost vs chosen plan cost and SAT-proving every covered scalar and 128-bit vector plan
xspe_eval_test(isel_core2_znver5 ${XSPE_CORE} ${XSPE_X86}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver5.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${CMAKE_CURRENT_LIST_DIR}/core2zn5.lisp)
set_tests_properties(isel_core2_znver5 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_core2_znver5 OPTS --workers ${XSPE_CTIL_WORKERS})
# Generic 128-bit SIMD host-tile lane cover for Cell SPU & PPU VMX (src/isel/cellvec.lisp):
# DEFINSN-derived SPU & VMX tiles, SAT self-checks, x86 SSE/AVX -> Cell, A64 NEON -> Cell, and VMX <-> SPU
xspe_eval_test(isel_cellvec ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_EL0} ${isel_ppc_cell} ${XSPE_SPU}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64} ${XSPE_ISEL_CELLVEC}
    ${CMAKE_CURRENT_LIST_DIR}/cellvec.lisp)
set_tests_properties(isel_cellvec PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_cellvec OPTS --workers ${XSPE_CTIL_WORKERS})
# a lane map done on all lanes at once (core's VMAP): each step of it proved against the map lane by lane
xspe_eval_test(isel_lanesatonce ${XSPE_CORE} ${isel_ppc_cell} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC} ${XSPE_ISEL_CELLVEC}
    ${CMAKE_CURRENT_LIST_DIR}/lanesatonce.lisp)
# core's spellings of a lane's value, each proved
xspe_eval_test(isel_lanevalues ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/lanevalues.lisp)
# every vector tile and lane view of the SPU and of VMX run as its instruction by the ISA's own executor
xspe_eval_test(isel_celltiles ${XSPE_CORE} ${isel_ppc_cell} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC} ${XSPE_ISEL_CELLVEC}
    ${CMAKE_CURRENT_LIST_DIR}/celltiles.lisp)
# Arbitrary cross-ISA automatic isel matrix with zero pair files and zero hand-written host tiles,
# plus neutral host-core hook checks (*never-static*, register-host-space-memory, :call-cost)
xspe_sh_files(isel_cross_sh4 "sh4" OFF)
xspe_eval_test(isel_cross_matrix ${XSPE_CORE} ${isel_r3k} ${XSPE_RV64} ${XSPE_OR1K} ${XSPE_MICROBLAZE}
    ${XSPE_LOONGARCH} ${isel_cross_sh4} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64} ${XSPE_ISEL_SH}
    ${CMAKE_CURRENT_LIST_DIR}/cross_matrix.lisp)
# R5900 -> x86-64, a PS2 build's: the VR4300's terms (a GPR's low 64 bits), and the auto pair's plans
# (XSPE_AUTO_PAIR_mipsx86, searched in parts by the fixture isel_r5900x86_search: tests/rec/eeplans.lisp); every
# plan proved, each load's address error against the block's alignment test
xspe_mips_files(isel_eebus r5900 ON)
set(isel_r5900_search_lisp ${XSPE_CORE} ${isel_eebus} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_MIPSX86} ${PROJECT_SOURCE_DIR}/tests/rec/eeplans.lisp)
xspe_eval_test(isel_r5900x86 ${isel_r5900_search_lisp} ${CMAKE_CURRENT_LIST_DIR}/r5900x86.lisp)
# a plan set (XSPE_PLAN_SET, cmake/planset.cmake): each of its plans proved before its use, a spoiled one left to the search;
# and which published set XSPE_PLAN_SET=auto takes
xspe_eval_test(isel_planset ${XSPE_CORE} ${isel_eebus} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86}
    ${CMAKE_CURRENT_LIST_DIR}/planset.lisp)
file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/planset/cache)
xspe_ctil_opts(TESTS isel_planset OPTS --workers 2 --set plan-set=${CMAKE_CURRENT_BINARY_DIR}/planset
    --set search-cache=${CMAKE_CURRENT_BINARY_DIR}/planset/cache)
add_test(NAME isel_plansetauto COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/plansetauto
    -P ${CMAKE_CURRENT_LIST_DIR}/plansetauto.cmake)
if(Python3_EXECUTABLE)
    add_test(NAME isel_plansetslow COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/plansetslow.py ${PROJECT_SOURCE_DIR}
        ${CMAKE_CURRENT_BINARY_DIR}/plansetslow ${CMAKE_COMMAND})
endif()
# the recompiler's rows (MIPS-REC-ROWS): a partial row under its guard, and the r0 form alone
xspe_eval_test(isel_eerows ${XSPE_CORE} ${isel_eebus} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_MIPSX86} ${CMAKE_CURRENT_LIST_DIR}/eerows.lisp)
# verify-plans :join views (unfolding reads, splitting outputs, hi[zero]=0 sampling) and R5900 gprq variants
add_test(NAME isel_verify_join
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_verify_join.rsp --eval ${xspe_ctil_cache_args}
        ${isel_r5900_search_lisp} ${CMAKE_CURRENT_LIST_DIR}/verifyjoin.lisp)
set_tests_properties(isel_verify_join PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
set_property(GLOBAL PROPERTY xspe_input_isel_verify_join "${isel_r5900_search_lisp};${CMAKE_CURRENT_LIST_DIR}/verifyjoin.lisp")
# Allegrex -> x86-64, a PSP build's: the R3000A's terms with no load delay; every plan proved, each load's address
# error against the block's alignment test
xspe_mips_files(isel_alxbus allegrex ON)
xspe_eval_test(isel_allegrexx86 ${XSPE_CORE} ${isel_alxbus} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${CMAKE_CURRENT_LIST_DIR}/allegrexx86.lisp)
# The N64's RSP -> x86-64 (mipsx86.lisp's :rsp: a 32-bit register in a host register's low half, as the
# R3000A's): each instruction with one GPR result, the conditions of the branches a block holds, the loads and
# stores of DMEM (a window, guest-mips.lisp); every plan proved. Both of the N64's models, as its build has them
xspe_mips_files(isel_rsp "vr4300;rsp" OFF)
xspe_eval_test(isel_rspx86 ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_rsp} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${CMAKE_CURRENT_LIST_DIR}/rspx86.lisp)
set_tests_properties(isel_rspx86 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_rspx86 OPTS --workers ${XSPE_CTIL_WORKERS})
# The N64's RSP -> A64 (el0 baseline): each instruction with one GPR result, the conditions of the branches a
# block holds, and the loads and stores of DMEM (a window, guest-mips.lisp); every plan proved
xspe_eval_test(isel_rspa64 ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/mips/vrhle.lisp ${isel_rsp} ${XSPE_A64_EL0}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64} ${XSPE_ISEL_MIPSA64} ${CMAKE_CURRENT_LIST_DIR}/rspa64.lisp)
set_tests_properties(isel_rspa64 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_rspa64 OPTS --workers ${XSPE_CTIL_WORKERS})
# and its vector instructions -> the Cell's vector hosts: the SPU, VMX, and PowerPC with VMX's tiles beside its own
xspe_eval_test(isel_rspcell ${XSPE_CORE} ${isel_rsp} ${isel_ppc_cell} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${XSPE_ISEL_CELLVEC} ${CMAKE_CURRENT_LIST_DIR}/rspcell.lisp)
set_tests_properties(isel_rspcell PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_rspcell OPTS --workers ${XSPE_CTIL_WORKERS})
# The Allegrex (the PSP's CPU, a 32-bit MIPS with no load delay) -> IA-32 (i686), the R3000A's pair on its
# description alone (allegrex, the flat memory): every covering sampled and proved, then the count of the
# instructions the pair covers, per instruction set (mipssets.lisp)
xspe_mips_files(isel_alx allegrex OFF)
i386_files(isel_alx_i386 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
xspe_eval_test(isel_alxi386 ${XSPE_CORE} ${isel_alx} ${isel_alx_i386}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p6.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386} ${CMAKE_CURRENT_LIST_DIR}/mipsi386h.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mipssets.lisp ${CMAKE_CURRENT_LIST_DIR}/alxi386.lisp)
# The IA-32 host's MMX register class on a Pentium MMX (p5) and a Pentium III (p6): the MMX tiles (search
# tiles), each kind's storage from the description's views, 64-bit values covered, proved and priced as blocks
i386_files(isel_mmx_p5 i586 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/featmmx.lisp)
xspe_eval_test(isel_i386mmx_p5 ${XSPE_CORE} ${isel_mmx_p5} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p5.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${CMAKE_CURRENT_LIST_DIR}/i386mmx.lisp)
i386_files(isel_mmx_p6 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/featsse.lisp)
xspe_eval_test(isel_i386mmx_p6 ${XSPE_CORE} ${isel_mmx_p6} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p6.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${CMAKE_CURRENT_LIST_DIR}/i386mmx.lisp)
# SPU -> IA-32 (i686), the PS3 on MS-DOS: a 128-bit register as four words of 32 bits (XSPE_AUTO_PAIR_spui386);
# every word's plan proved
i386_files(isel_spu_i386 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
xspe_eval_test(isel_spui386 ${XSPE_CORE} ${XSPE_SPU} ${isel_spu_i386} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p6.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386}
    ${XSPE_ISEL_SPUI386} ${CMAKE_CURRENT_LIST_DIR}/spui386.lisp)
set_tests_properties(isel_spui386 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_spui386 OPTS --workers ${XSPE_CTIL_WORKERS})
# 680x0 -> 680x0: the 68020 as its own host and as the 68000's, the 68060 as its own
# (src/isel/m68k.lisp, pair.lisp), every covering against the guest instruction on random inputs
xspe_m68k_files(isel_m68k_files "m68000;m68020;m68060")
xspe_eval_test(isel_m68k ${XSPE_CORE} ${isel_m68k_files} ${XSPE_ISEL_CORE} ${XSPE_ISEL_M68K}
    ${CMAKE_CURRENT_LIST_DIR}/m68k.lisp)
# 680x0 host tiles derived from src/isa/m68k DEFINSNs (src/isel/m68k.lisp): semantic soundness and encode/decode round-trip
xspe_eval_test(isel_m68ktiles ${XSPE_CORE} ${isel_m68k_files} ${XSPE_ISEL_CORE} ${XSPE_ISEL_M68K}
    ${CMAKE_CURRENT_LIST_DIR}/m68ktiles.lisp)
# m68000 -> x86-64: the zero-file auto pair's coverage (XSPE_AUTO_PAIR_m68kx86), then the plans the Mega Drive recompiler
# takes, checked on 50 random inputs and proved by SAT (exact register results and 16-bit SR/CCR updates)
xspe_m68k_files(isel_m68kx86_files "m68000")
xspe_eval_test(isel_m68kx86 ${XSPE_CORE} ${isel_m68kx86_files} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_M68KX86} ${CMAKE_CURRENT_LIST_DIR}/m68kx86.lisp)
set_tests_properties(isel_m68kx86 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_m68kx86 OPTS --workers ${XSPE_CTIL_WORKERS})
# SuperH -> SuperH: the SH-2 as its own host and as the SH-1's, the SH-4 as its own
# (src/isel/sh.lisp, pair.lisp), every covering against the guest instruction on random inputs
xspe_eval_test(isel_sh ${XSPE_CORE} ${XSPE_SH} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SH}
    ${CMAKE_CURRENT_LIST_DIR}/sh.lisp)
# SuperH host tiles derived from src/isa/sh DEFINSNs (src/isel/sh.lisp): semantic soundness and encode/decode round-trip
xspe_eval_test(isel_shtiles ${XSPE_CORE} ${XSPE_SH} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SH}
    ${CMAKE_CURRENT_LIST_DIR}/shtiles.lisp)
# PDP-11 -> PDP-11: the J-11 as its own host and as the LSI-11's, the 11/70 as its own
# (src/isel/p11.lisp, pair.lisp), every covering against the guest instruction on random inputs
xspe_eval_test(isel_p11 ${XSPE_CORE} ${XSPE_PDP11} ${XSPE_ISEL_CORE} ${XSPE_ISEL_P11}
    ${CMAKE_CURRENT_LIST_DIR}/p11.lisp)
# PDP-11 host tiles derived from src/isa/pdp11 DEFINSNs (src/isel/p11.lisp): semantic soundness and encode/decode round-trip
xspe_eval_test(isel_p11tiles ${XSPE_CORE} ${XSPE_PDP11} ${XSPE_ISEL_CORE} ${XSPE_ISEL_P11}
    ${CMAKE_CURRENT_LIST_DIR}/p11tiles.lisp)
# Alpha -> Alpha: the EV67 as its own host and as the EV4's and the EV56's, the EV5 as its own
# (src/isel/alpha.lisp, pair.lisp), every covering against the guest instruction on random inputs
xspe_eval_test(isel_alpha ${XSPE_CORE} ${XSPE_ALPHA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_ALPHA}
    ${CMAKE_CURRENT_LIST_DIR}/alpha.lisp)
# Alpha host tiles derived from src/isa/alpha DEFINSNs and DEFREGS :zero aliases (src/isel/alpha.lisp): soundness and round-trip
xspe_eval_test(isel_alphatiles ${XSPE_CORE} ${XSPE_ALPHA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_ALPHA}
    ${CMAKE_CURRENT_LIST_DIR}/alphatiles.lisp)
# JVM -> JVM: SE 21 as its own host and as JDK 1.0.2's (src/isel/jvm.lisp, pair.lisp)
xspe_jvm_files(isel_jvm_l "jdk102;se21")
xspe_eval_test(isel_jvmtiles ${XSPE_CORE} ${isel_jvm_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_JVM}
    ${CMAKE_CURRENT_LIST_DIR}/jvmtiles.lisp)
xspe_eval_test(isel_jvm ${XSPE_CORE} ${isel_jvm_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_JVM}
    ${CMAKE_CURRENT_LIST_DIR}/jvm.lisp)
# Fixed-depth stack results and stack pointer updates on register hosts.
xspe_eval_test(isel_wasm_stack ${XSPE_CORE} ${XSPE_WASM} ${XSPE_A64_EL0} ${isel_ppc_cell} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64} ${XSPE_ISEL_PPC} ${XSPE_ISEL_X86} ${isel_x86_tiles}
    ${CMAKE_CURRENT_LIST_DIR}/wasm.lisp)
# Erlang BEAM -> BEAM: otp27 as its own host and as otp24's (src/isel/beam.lisp, pair.lisp)
xspe_beam_files(isel_beam_l "otp24;otp27")
xspe_eval_test(isel_beamtiles ${XSPE_CORE} ${isel_beam_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_BEAM}
    ${CMAKE_CURRENT_LIST_DIR}/beamtiles.lisp)
xspe_eval_test(isel_beam ${XSPE_CORE} ${isel_beam_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_BEAM}
    ${CMAKE_CURRENT_LIST_DIR}/beam.lisp)
# CIL -> CIL: net8 as its own host and as ecma335's (src/isel/cil.lisp, pair.lisp)
xspe_cil_files(isel_cil_l "ecma335;net8")
xspe_eval_test(isel_ciltiles ${XSPE_CORE} ${isel_cil_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CIL}
    ${CMAKE_CURRENT_LIST_DIR}/ciltiles.lisp)
xspe_eval_test(isel_cil ${XSPE_CORE} ${isel_cil_l} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CIL}
    ${CMAKE_CURRENT_LIST_DIR}/cil.lisp)
# USSE programs (the PS Vita's shaders) -> core:grv -> SPIR-V (src/isel/ussegrv.lisp + grvspv.lisp): the plans, each
# covering against the USSE semantics on samples; the translator evaluated and lowered (the same modules); spirv-val
# on its modules; the interpreter against the device (the RSX's runner, gpurun.c)
set(ussespv_lisp ${XSPE_CORE} ${XSPE_USSE} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${grvspv_grv_unsafe} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvspv_plans_unsafe} ${XSPE_ISEL_USSEGRV})
xspe_eval_test(isel_ussespv ${ussespv_lisp} ${CMAKE_CURRENT_LIST_DIR}/ussespv.lisp)
xspe_lower_test(ussespv ${ussespv_lisp} ${CMAKE_CURRENT_LIST_DIR}/usselow.lisp)
add_test(NAME isel_ussespv_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_ussespv_val.rsp -DVAL=${XSPE_SPIRV_VAL}
        -DSPV_ENV=vulkan1.2
        "-DINPUT=${ussespv_lisp};${CMAKE_CURRENT_LIST_DIR}/usselow.lisp;${CMAKE_CURRENT_LIST_DIR}/usseval.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/usseval -P ${CMAKE_CURRENT_LIST_DIR}/usseval.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_ussespv_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_ussespv_gpu.rsp ${XSPE_VK_PINNED_CC_ARG}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${ussespv_lisp};${CMAKE_CURRENT_LIST_DIR}/ussegpu.lisp" -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ussegpu -P ${CMAKE_CURRENT_LIST_DIR}/rsxgpu.cmake)
    set_tests_properties(isel_ussespv_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# The USSE as a host (src/isel/usse.lisp): lane bodies covered by tiles from the USSE's own semantics, the words
# found by the ISA's decode inverted (src/isa/usse/enc.lisp), run on the USSE's interpreter against the bodies
xspe_eval_test(isel_usse ${XSPE_CORE} ${XSPE_USSE} ${XSPE_USSE_COST} ${XSPE_ISEL_CORE} ${XSPE_ISEL_USSE}
    ${CMAKE_CURRENT_LIST_DIR}/usse.lisp)
# GCN's ALU opcodes (the PS4's shaders) as core:grv nodes and in the scalar walk (src/isel/amdgrv.lisp, guest-gcn.lisp):
# each plan proved as it is made, then folded on the rows that hold the bodies (tests/isa/gcn/vectors.lisp)
set(gcngrv_lisp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/amdsrc.lisp ${XSPE_GCN} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${XSPE_ISEL_GCNGRV}
    ${PROJECT_SOURCE_DIR}/tests/isa/gcn/vectors.lisp)
xspe_eval_test(isel_gcngrv ${gcngrv_lisp} ${PROJECT_SOURCE_DIR}/tests/isa/rdna/floatcard.lisp ${CMAKE_CURRENT_LIST_DIR}/gcngrv.lisp)
xspe_lower_test(gcngrv ${gcngrv_lisp} ${CMAKE_CURRENT_LIST_DIR}/gcnlow.lisp)
# RDNA's (the PS5's) the same way, each body against its own nodes
xspe_eval_test(isel_rdnagrv ${XSPE_CORE} ${XSPE_RDNA_GFX1013} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${XSPE_ISEL_RDNAGRV}
    ${PROJECT_SOURCE_DIR}/tests/isa/rdna/halfcard.lisp ${PROJECT_SOURCE_DIR}/tests/isa/rdna/floatcard.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rdnagrv.lisp)
# PICA200 programs (the 3DS's shaders) -> core:grv -> SPIR-V (src/isel/picagrv.lisp + src/isel/grvspv.lisp):
# the plans, each covering against the PICA semantics on samples
set(picaspv_lisp ${XSPE_CORE} ${XSPE_PICA} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${grvspv_grv_unsafe} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvspv_plans_unsafe} ${XSPE_ISEL_PICAGRV})
xspe_eval_test(isel_picaspv ${picaspv_lisp} ${CMAKE_CURRENT_LIST_DIR}/picaspv.lisp)
# the run-time translator (src/isel/picagrv.lisp + grvspv.lisp): lowered to C, its modules' hashes (pvtlow.lisp);
# its modules valid (spirv-val); and on the device against the interpreter (pvtgpu.lisp, the RSX's runner)
xspe_lower_test(picaspvt ${picaspv_lisp} ${CMAKE_CURRENT_LIST_DIR}/pvtlow.lisp)
add_test(NAME isel_picaspvt_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_picaspvt_val.rsp -DVAL=${XSPE_SPIRV_VAL}
        -DSPV_ENV=vulkan1.2 "-DINPUT=${picaspv_lisp};${CMAKE_CURRENT_LIST_DIR}/pvtgpu.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/pvtval -P ${CMAKE_CURRENT_LIST_DIR}/usseval.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_picaspvt_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_picaspvt_gpu.rsp ${XSPE_VK_PINNED_CC_ARG}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${picaspv_lisp};${CMAKE_CURRENT_LIST_DIR}/pvtgpu.lisp" -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/pvtgpu -P ${CMAKE_CURRENT_LIST_DIR}/rsxgpu.cmake)
    set_tests_properties(isel_picaspvt_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# the PICA200 as a host (src/isel/pica.lisp): its tiles from its lane semantics, lane expressions covered,
# assembled and run in its interpreter against the expression
xspe_eval_test(isel_pica ${XSPE_CORE} ${XSPE_PICA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PICA} ${CMAKE_CURRENT_LIST_DIR}/pica.lisp)
# the PS1's blend modes matched onto the PICA's blend unit (PICA-BLEND-MATCH): searched, proved by SAT
xspe_eval_test(isel_picabl ${XSPE_CORE} ${XSPE_PICA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PICA} ${CMAKE_CURRENT_LIST_DIR}/picabl.lisp)
# AArch32 host tiles derived from src/isa/arm/a32 DEFINSNs (src/isel/a32.lisp): semantic soundness and encode/decode round-trip
xspe_isa_with_models(isel_a32_host a32 ${PROJECT_SOURCE_DIR}/src/isa/arm/a32 "v7a;v5te" ${XSPE_A32_FLAT})
# Form and compound tile lengths against the descriptions' encoders.
xspe_m6502_files(isel_size_m65 "mos6502;w65c816" OFF)
xspe_eval_test(isel_encoded_size ${XSPE_CORE} ${isel_size_m65} ${isel_a32_host} ${isel_m68kx86_files}
    ${XSPE_M6800} ${XSPE_M6809} ${XSPE_CLIPPER} ${XSPE_MEP} ${XSPE_GBSM83} ${XSPE_Z80}
    ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/encoded-size.lisp)
xspe_eval_test(isel_a32tiles ${XSPE_CORE} ${isel_a32_host} ${PROJECT_SOURCE_DIR}/src/isa/arm/a32/cost.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_A32} ${CMAKE_CURRENT_LIST_DIR}/a32tiles.lisp)
# AArch32 -> x86-64 (src/isel/a32x86.lisp): the plans of the instructions
# a32names.lisp lists, checked on samples, the conditions' plans, and each
# covering proved by SAT (a32x86p.lisp); on the Vita's model, a9, whatever the
# build's XSPE_A32_MODELS
xspe_isa_with_models(isel_a32_a9 a32 ${PROJECT_SOURCE_DIR}/src/isa/arm/a32 a9 ${XSPE_A32_FLAT})
set(isel_a32x86_lisp ${XSPE_CORE} ${isel_a32_a9} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_A32X86}
    ${CMAKE_CURRENT_LIST_DIR}/a32h.lisp ${CMAKE_CURRENT_LIST_DIR}/a32names.lisp)
xspe_eval_test(isel_a32 ${isel_a32x86_lisp} ${CMAKE_CURRENT_LIST_DIR}/a32.lisp)
xspe_eval_test(isel_prove_a32 ${isel_a32x86_lisp} ${CMAKE_CURRENT_LIST_DIR}/provea32.lisp)
# ... and over the whole table, as a kit build searches it: every plan checked on samples, the ones no sample
# reaches proved (a32all.lisp); minutes in XSPE_CTIL_WORKERS workers: labelled slow
set(isel_a32x86_all_lisp ${isel_a32x86_lisp})
list(REMOVE_ITEM isel_a32x86_all_lisp ${CMAKE_CURRENT_LIST_DIR}/a32names.lisp)
xspe_eval_test(isel_a32_all ${isel_a32x86_all_lisp} ${CMAKE_CURRENT_LIST_DIR}/a32all.lisp)
set_tests_properties(isel_a32_all PROPERTIES TIMEOUT 3600
    PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_a32_all OPTS --workers ${XSPE_CTIL_WORKERS})
set_property(TEST isel_a32_all APPEND PROPERTY LABELS slow)
# isel_a32's and isel_prove_a32's search (a32names.lisp, PAIR-SEARCH) once for both
xspe_search_fixture(isel_a32_search TESTS isel_a32 isel_prove_a32 INPUT ${isel_a32x86_lisp})
# DEFPREDICATE / A32 cond-as-block & Thumb ITSTATE guarded-block unit tests (non-golden)
set(isel_a32cond_rec
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/regmap.lisp)
xspe_rec_auto_regmap(isel_a32cond_rec "${CMAKE_CURRENT_BINARY_DIR}/gen/rec" a32 x86)
list(APPEND isel_a32cond_rec
    ${PROJECT_SOURCE_DIR}/src/rec/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/emit.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/shortwords.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/emitx86.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/vec.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/space.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/gen.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/genx86.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/block.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/lcode.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/guest.lisp)
add_test(NAME isel_a32cond
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_a32cond.rsp --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${isel_a32_a9} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${isel_a32cond_rec} ${CMAKE_CURRENT_LIST_DIR}/a32cond.lisp)
set_tests_properties(isel_a32cond PROPERTIES PASS_REGULAR_EXPRESSION "a32cond: PASS")
add_test(NAME isel_a32pc
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_a32pc.rsp --eval ${xspe_ctil_cache_args}
        ${XSPE_CORE} ${isel_a32_a9} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${isel_a32cond_rec} ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/a32pc.lisp)
set_tests_properties(isel_a32pc PROPERTIES PASS_REGULAR_EXPRESSION "a32pc: PASS")
# the generic front's (src/isel/front.lisp) other clients on the x86-64 table: the SPU (128-bit
# registers, the local store as a declared space) and A64 (the wide space, register 31, NZCV),
# every covering checked on samples and proved
xspe_eval_test(isel_spux86 ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/x86model.lisp ${CMAKE_CURRENT_LIST_DIR}/spux86.lisp)
xspe_eval_test(isel_spuchan ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/x86model.lisp ${CMAKE_CURRENT_LIST_DIR}/spuchan.lisp)
# the quadword bit shifts and rotates on a build CPU with AVX2 and no AVX-512 (Zen 3's features)
set(xspe_x86_zen3 ${XSPE_X86})
list(TRANSFORM xspe_x86_zen3 REPLACE "src/isa/x86/hostall\\.lisp$" "tests/isel/hostzen3.lisp")
xspe_eval_test(isel_spux86_avx2 ${XSPE_CORE} ${XSPE_SPU} ${xspe_x86_zen3} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_SPUX86} ${CMAKE_CURRENT_LIST_DIR}/spux86q.lisp)
# the PPU's fused singles on that CPU, in an hle build
xspe_eval_test(isel_ppu_fused_avx2 ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp ${XSPE_PPC} ${XSPE_SPU}
    ${xspe_x86_zen3} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86}
    ${CMAKE_CURRENT_LIST_DIR}/ppufp3.lisp)
set_tests_properties(isel_ppu_fused_avx2 PROPERTIES TIMEOUT 3600)
# the A64 plans of a fixed sample (*a64-x86-sample*, tests/isel/a64x86.lisp): searched in XSPE_CTIL_WORKERS workers, each test taking as
# many of ctest's jobs, then each checked on samples and proved
# A64 host tiles derived from src/isa/arm/a64 DEFINSNs (src/isel/a64.lisp, a64vec.lisp):
# semantic soundness and encode/decode round-trip across integer, scalar FP, and 128-bit NEON tiles
xspe_eval_test(isel_a64tiles ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_A64} ${CMAKE_CURRENT_LIST_DIR}/a64tiles.lisp)
set_tests_properties(isel_a64tiles PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_a64tiles OPTS --workers ${XSPE_CTIL_WORKERS})
# the PS3's pairs onto A64, the auto pairs "ppca64" and "spua64": their plans searched in parts ahead of isel_ppca64,
# isel_spua64 and rec_spua64 by the fixtures rec_spua64_*_search (tests/rec/tests.cmake, tests/rec/spua64plans.lisp),
# whose files these are, so that a test reading them first finds the parts' plans in the search cache
set(isel_a64_pair_lisp ${XSPE_PPC} ${XSPE_SPU} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_A64} ${XSPE_ISEL_PPCA64} ${XSPE_ISEL_SPUA64}
    ${PROJECT_SOURCE_DIR}/tests/rec/spua64plans.lisp)
set(isel_a64_search_lisp ${XSPE_CORE} ${isel_a64_pair_lisp})
# SPU -> A64, the auto pair "spua64", through the generic front (front.lisp, a64vec.lisp), its plans searched in
# parts by the fixture rec_spua64_spu_search (tests/rec/tests.cmake), search-pair loading that pair's parts alone:
# 128-bit registers in derived NEON tiles, local store as a declared space, every covering
# checked on samples, proved by SAT, and every emitted A64 tile round-tripped through decode
xspe_eval_test(isel_spua64 ${isel_a64_search_lisp} ${CMAKE_CURRENT_LIST_DIR}/spua64.lisp)
set_tests_properties(isel_spua64 PROPERTIES TIMEOUT 3600 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_spua64 OPTS --workers ${XSPE_CTIL_WORKERS} --set search-pair=spua64)
# the PPU's instructions with an A64 plan (the A64 recompiler's native set): the auto pair's plans, searched in parts
# by the fixture rec_spua64_ppu_search (tests/rec/tests.cmake); search-pair loads that pair's parts alone, not SPU's
xspe_eval_test(isel_ppca64 ${isel_a64_search_lisp} ${CMAKE_CURRENT_LIST_DIR}/ppca64.lisp)
set_tests_properties(isel_ppca64 PROPERTIES TIMEOUT 3600 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_ppca64 OPTS --workers ${XSPE_CTIL_WORKERS} --set search-pair=ppca64)
# the PPU's floats onto A64 in an hle build, the kit's (isel_ppca64 has no build model: the FPSCR's flags are kept)
xspe_eval_test(isel_ppca64_floats ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp
    ${isel_a64_pair_lisp} ${CMAKE_CURRENT_LIST_DIR}/ppca64fp.lisp)
set_tests_properties(isel_ppca64_floats PROPERTIES TIMEOUT 3600 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_ppca64_floats OPTS --workers ${XSPE_CTIL_WORKERS} --set search-pair=ppca64)
# the recompiler's glue as goals in the core vocabulary (src/isel/glue.lisp), covered on each host's own tiles
# and proved: x86-64 (the tiles the build made once, its plans beside emitx86.lisp's forms), A64, RV64, PPC64
# and the CDC 6600; IA-32 alone (its forms and x86-64's are not loaded together)
xspe_cdc60_files(isel_glue_c60 "cdc6600" ON)
xspe_eval_test(isel_glue ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_RV64} ${isel_ppc_cell} ${isel_glue_c60}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${XSPE_ISEL_A64} ${XSPE_ISEL_RV64} ${XSPE_ISEL_PPC}
    ${XSPE_ISEL_C60} ${CMAKE_CURRENT_LIST_DIR}/glue.lisp)
i386_files(isel_glue_i386 i486 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
xspe_eval_test(isel_glue_i386 ${XSPE_CORE} ${isel_glue_i386} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386}
    ${CMAKE_CURRENT_LIST_DIR}/glue386.lisp)
xspe_eval_test(isel_hosthook_i386 ${XSPE_CORE} ${isel_glue_i386} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386}
    ${CMAKE_CURRENT_LIST_DIR}/hosthook.lisp)
xspe_eval_test(isel_a64x86 ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64X86}
    ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/a64x86.lisp)
set_tests_properties(isel_a64x86 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_a64x86 OPTS --workers ${XSPE_CTIL_WORKERS})
# the prover's memo of SAT questions (src/isel/prove.lisp, AIG-SAT-MEMO): a question asked again, its nodes numbered
# otherwise, answered from the memo as the solver answers it; then A64 searches with the memo off, on and on again,
# the same plans each time
xspe_eval_test(isel_satmemo ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64X86}
    ${CMAKE_CURRENT_LIST_DIR}/satmemo.lisp)
# with no search cache: it says who answered, the memo or the solver
xspe_ctil_opts(TESTS isel_satmemo OPTS --set search-cache=)
# the solver's answers in the build's search cache (AIG-SAT-MEMO): the same answers, counts and plans with none, an empty
# one, a full one and under --cache-verify; a damaged or a wrong entry, and another solver's (ctil3)
set(satkept_other "")
if(TARGET ctil3)
    set(satkept_other -DOTHER=$<TARGET_FILE:ctil3>
        "-DENGINES=${PROJECT_BINARY_DIR}/tools/ctil/engine-satcore-3.c\\;${PROJECT_BINARY_DIR}/tools/ctil/engine-satcore-4.c")
endif()
add_test(NAME isel_satkept
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_satkept.rsp
        -DMOVED=$<TARGET_FILE:ctil_moved> ${satkept_other}
        "-DINPUT=${XSPE_CORE};${XSPE_A64_EL0};${XSPE_X86};${XSPE_ISEL_CORE};${XSPE_ISEL_X86};${XSPE_ISEL_A64X86};${CMAKE_CURRENT_LIST_DIR}/satkept.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/satkept -P ${CMAKE_CURRENT_LIST_DIR}/satkept.cmake)
# every A64 instruction on the x86-64 table with no list (src/isel/autopair.lisp, the recompiler's plans): which have a
# proved plan, and each refusal's reason; a sixteenth of the instructions per test (ctil --set part=K)
foreach(k RANGE 0 15)
    xspe_eval_test(isel_a64x86auto_${k} ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${XSPE_ISEL_A64X86} ${CMAKE_CURRENT_LIST_DIR}/a64x86au.lisp)
    set_tests_properties(isel_a64x86auto_${k} PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
    xspe_ctil_opts(TESTS isel_a64x86auto_${k} OPTS --workers ${XSPE_CTIL_WORKERS} --set part=${k})
endforeach()
# A64 on the A64 table, the zero-file auto pair a64a64 (cmake/pairplans.cmake): nx and ounce
# programs recompiled on an A64 host (#2046). Proves wide-space access, sample plans, lazy NZCV, and mutants.
xspe_eval_test(isel_a64a64 ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64} ${XSPE_ISEL_A64A64}
    ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/a64a64.lisp)
set_tests_properties(isel_a64a64 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_a64a64 OPTS --workers ${XSPE_CTIL_WORKERS})
# A64 non-loop crypto & CRC instructions on x86-64 pinned to znver4 (AES-NI/VAES, SHA, PCLMULQDQ, SSE4.2 CRC32)
xspe_eval_test(isel_a64x86crypto ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64X86} ${CMAKE_CURRENT_LIST_DIR}/a64x86crypto.lisp)
set_tests_properties(isel_a64x86crypto PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_a64x86crypto OPTS --workers ${XSPE_CTIL_WORKERS})
# the C bitcode on x86-64 (src/isel/cbcx86.lisp, the auto pair): its coverage, then what tools/xcc's programs
# run as, each proved
xspe_eval_test(isel_cbcx86 ${XSPE_CORE} ${XSPE_CBC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_CBCX86}
    ${CMAKE_CURRENT_LIST_DIR}/cbcx86.lisp)
set_tests_properties(isel_cbcx86 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_cbcx86 OPTS --workers ${XSPE_CTIL_WORKERS})
# the same in the native memory mode (XSPE_CBC_NATIVE: 64-bit addresses, the wide space at base 0), every plan proved
xspe_eval_test(isel_cbcx86_native ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/cbcnative.lisp ${XSPE_CBC} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_CBCX86} ${CMAKE_CURRENT_LIST_DIR}/cbcx86.lisp)
set_tests_properties(isel_cbcx86_native PROPERTIES
    PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_cbcx86_native OPTS --workers ${XSPE_CTIL_WORKERS})
# the structurizer (src/isel/struct.lisp, Ramsey's placement, for any guest): named graphs, lowered to C
# (structc.lisp, lower_struct) and evaluated, then random graphs walked through the graph and through
# the tokens, and structured exactly when they are reducible (struct.lisp, isel_struct)
set(struct_lisp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${PROJECT_SOURCE_DIR}/src/isel/struct.lisp)
xspe_eval_test(isel_struct ${struct_lisp} ${CMAKE_CURRENT_LIST_DIR}/structc.lisp ${CMAKE_CURRENT_LIST_DIR}/struct.lisp)
xspe_lower_test(struct ${struct_lisp} ${CMAKE_CURRENT_LIST_DIR}/structc.lisp)
# SM53's integer instructions on SPIR-V's scalar tiles (src/isel/spv.lisp, :spv-scalar) through the generic
# front: no pair code (step 9); each plan checked on samples and proved, the others counted by reason
set(sm53spv_lisp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_NVSASS_SM53} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV})
set(grvspv_xl_lisp ${grvspv_grv_unsafe} ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_unsafe} ${XSPE_ISEL_GRVXL})
xspe_eval_test(isel_sm53brx ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53brx.lisp)
xspe_eval_test(isel_sm53ldg ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53ldg.lisp)
xspe_eval_test(isel_sm53quad ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53quad.lisp)
xspe_eval_test(isel_sm53fset ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53fset.lisp)
# the translator's cover on grv: which uint operands each kind reads past their low 32 bits (core's LOW-BITS-ONLY-P), and
# each row of the instructions that compare, shift or take fields proved (VSET, VSETP, VMNMX: a signed immediate)
xspe_eval_test(isel_sm53rows ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53rows.lisp)
xspe_eval_test(isel_sm53spv ${sm53spv_lisp} ${PROJECT_SOURCE_DIR}/src/isel/gpuxl.lisp ${CMAKE_CURRENT_LIST_DIR}/sm53spv.lisp)
xspe_ctil_opts(TESTS isel_sm53spv OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm53spv PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_eval_test(isel_sm53spv_f64 ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/sm53spvf64.lisp)
xspe_eval_test(isel_spvxl_modes ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/spvxlmodes.lisp)
# the generated run-time translator (src/isel/grvxl.lisp -> core:grv -> src/isel/grvspv.lisp) on SM53 (sm53xl.lisp):
# straight code, branches that diverge, loops, BRX, calls and dynamic CRS; lowered to C, its modules'
# hashes and each reason it refuses (sm53low.lisp); its modules valid for Vulkan 1.2 (spirv-val); and on the
# device against the interpreter, bit for bit (sm53gpu.lisp, the RSX's runner)
xspe_lower_test(sm53spv ${sm53spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53xl.lisp ${CMAKE_CURRENT_LIST_DIR}/sm53low.lisp)
add_test(NAME isel_sm53spv_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_sm53spv_val.rsp -DVAL=${XSPE_SPIRV_VAL} -DSPV_ENV=vulkan1.2
        "-DINPUT=${sm53spv_lisp};${grvspv_xl_lisp};${CMAKE_CURRENT_LIST_DIR}/sm53xl.lisp;${CMAKE_CURRENT_LIST_DIR}/sm53gpu.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm53val -P ${CMAKE_CURRENT_LIST_DIR}/usseval.cmake)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_sm53spv_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_sm53spv_gpu.rsp ${XSPE_VK_PINNED_CC_ARG}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${sm53spv_lisp};${grvspv_xl_lisp};${CMAKE_CURRENT_LIST_DIR}/sm53xl.lisp;${CMAKE_CURRENT_LIST_DIR}/sm53gpu.lisp"
            -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm53gpu
            -P ${CMAKE_CURRENT_LIST_DIR}/rsxgpu.cmake)
    set_tests_properties(isel_sm53spv_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# SM53's integer instructions on the ROCm host's RDNA tiles (src/isel/rdna.lisp, :rdna-scalar: the VALU opcodes of
# src/isa/rdna's semantics) through the generic front, as isel_sm53spv onto SPIR-V: each plan checked on samples
# and proved, the others counted by reason. Priced by the RX 6700 XT's RDNA model (navi22-rdna, src/isa/rdna/cost), the host's own, the
# same in every build
set(sm53rdna_lisp ${sm53spv_lisp} ${XSPE_RDNA_GFX1030} ${PROJECT_SOURCE_DIR}/src/isel/rdna.lisp)
xspe_eval_test(isel_sm53rdna ${sm53rdna_lisp} ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/sm53rdna.lisp)
# its search in XSPE_CTIL_WORKERS workers, as the other plan tests' (the plans are the same with any count:
# isel_workers): in ctil alone it sits at the cons container's bound, past it with one more key in the front
xspe_ctil_opts(TESTS isel_sm53rdna OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm53rdna PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# SM53's integer, float and constant-buffer instructions on the DXIL host's scalar/float tiles
# (src/isel/dxil.lisp: :dxil-gpu, :dxil-float, :dxil-float-any) through host-gpu and the generic front.
set(sm53dxil_lisp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_NVSASS_SM53} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL})
set(grvdxil_xl_lisp ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp ${grvdxil_plans_exact} ${XSPE_ISEL_GRVXL})
xspe_eval_test(isel_sm53dxil ${sm53dxil_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53dxil.lisp)
xspe_ctil_opts(TESTS isel_sm53dxil OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm53dxil PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
find_program(XSPE_DXC dxc)
set(sm53dxil_dxilval_target "")
set(sm53dxil_dxil_dll "")
if(TARGET dxilval)
    set(sm53dxil_dxilval_target $<TARGET_FILE:dxilval>)
    file(GLOB sm53dxil_dxil_dlls "C:/Program Files (x86)/Windows Kits/10/bin/*/x64/dxil.dll")
    list(SORT sm53dxil_dxil_dlls ORDER DESCENDING)
    if(sm53dxil_dxil_dlls)
        list(GET sm53dxil_dxil_dlls 0 sm53dxil_dxil_dll)
    endif()
endif()
add_test(NAME isel_sm53dxil_xl
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_sm53dxil_xl.rsp
        -DDXC=${XSPE_DXC} -DDXILVAL=${sm53dxil_dxilval_target} -DDXIL_DLL=${sm53dxil_dxil_dll}
        "-DINPUT=${sm53dxil_lisp};${grvdxil_xl_lisp};${CMAKE_CURRENT_LIST_DIR}/sm53dxilxl.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm53dxilxl
        -P ${CMAKE_CURRENT_LIST_DIR}/sm53dxilval.cmake)
xspe_ctil_opts(TESTS isel_sm53dxil_xl OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm53dxil_xl PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_eval_test(isel_dxil_refusals ${sm53dxil_lisp} ${grvdxil_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/dxil_refusals.lisp)
xspe_ctil_opts(TESTS isel_dxil_refusals OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_dxil_refusals PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# the ROCm host's generated translator (src/isel/grvxl.lisp -> core:grv -> src/isel/grvrdna.lisp)
# lowered to C: its kernels' sizes and hashes and what it refuses (sm53rx.lisp, sm53rxlow.lisp)
set(sm53rx_lisp ${sm53rdna_lisp} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp
    ${XSPE_ISEL_GRVXL} ${CMAKE_CURRENT_LIST_DIR}/sm53rx.lisp)
xspe_lower_test(sm53rdna ${sm53rx_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53rxlow.lisp)
xspe_eval_test(isel_sm53rx_exec ${sm53rx_lisp} ${CMAKE_CURRENT_LIST_DIR}/sm53rxexec.lisp)
xspe_ctil_opts(TESTS isel_sm53rx_exec OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm53rx_exec PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# the same programs both ways (sm53rdnagpu.lisp): the SPIR-V translator's modules on Vulkan and the ROCm host's
# translator's kernels (its dwords in a code object of src/isa/rdna/elf.lisp) through ROCm, each against the
# interpreter and the two result buffers against each other (rocmgpu.cmake; SKIP without XSPE_ROCM_DIR, /dev/kfd
# or a GPU; the Vulkan half only where the build has Vulkan)
set(xspe_sm53rdna_vk)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    set(xspe_sm53rdna_vk -DGPURUN=${CMAKE_CURRENT_LIST_DIR}/gpurun.c -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB})
endif()
add_test(NAME isel_sm53rdna_gpu
    COMMAND ${CMAKE_COMMAND} ${xspe_rocm_args} ${xspe_sm53rdna_vk}
        "-DINPUT=${sm53rx_lisp};${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp;${grvspv_plans_unsafe};${CMAKE_CURRENT_LIST_DIR}/sm53xl.lisp;${CMAKE_CURRENT_LIST_DIR}/sm53rdnagpu.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm53rdnagpu -P ${CMAKE_CURRENT_LIST_DIR}/rocmgpu.cmake)
set_tests_properties(isel_sm53rdna_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 3600)
# what a kit with the ROCm host does, lowered whole with the hsa resolute (sm53rxkit.lisp, rocmkit.cmake): the
# translator, the code object writer and the dispatch in C, each program against the interpreter (lowered too)
add_test(NAME rdna_kit_gpu
    COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DROCM=${XSPE_ROCM_DIR} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rdna_kit_gpu.rsp
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DPREFIX=${XSPE_PREFIX}
        "-DINPUT=${sm53rx_lisp};${PROJECT_SOURCE_DIR}/src/isa/rdna/host.lisp;${CMAKE_CURRENT_LIST_DIR}/rocmmod.lisp;${CMAKE_CURRENT_LIST_DIR}/sm53rxkit.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rdna_kit_gpu -P ${CMAKE_CURRENT_LIST_DIR}/rocmkit.cmake)
set_tests_properties(rdna_kit_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 1800)
# the same SM53 programs timed through ROCm and through Vulkan (sm53bench.lisp, rocmbench.cmake): a target, not a
# test (`ninja rocm_bench`; -DXSPE_ROCM_BENCH_ARGS="-DINVOCATIONS=...;-DLENGTH=...;-DITERS=...;-DROUNDS=...;-DPASSES=..."),
# as a time decides nothing here; isel_sm53rdna_bench runs it small, so the bench keeps working and every
# timed run keeps agreeing with the interpreter
set(xspe_rocm_bench_args -DCC=${CMAKE_C_COMPILER} -DROCM=${XSPE_ROCM_DIR} -DCTIL=$<TARGET_FILE:ctil> "${xspe_test_caches}"
    -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/hsarun.c)
set(xspe_rocm_bench_input "${sm53rx_lisp};${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp;${grvspv_plans_unsafe};${CMAKE_CURRENT_LIST_DIR}/sm53xl.lisp;${CMAKE_CURRENT_LIST_DIR}/sm53bench.lisp")
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    list(APPEND xspe_rocm_bench_args -DGPURUN=${CMAKE_CURRENT_LIST_DIR}/gpurun.c -DVKINC=${XSPE_VULKAN_INCLUDE}
        -DVKLIB=${XSPE_VULKAN_LIB})
endif()
set(XSPE_ROCM_BENCH_ARGS "" CACHE STRING "rocm_bench's sizes: -DINVOCATIONS=, -DLENGTH=, -DITERS=, -DROUNDS=, -DPASSES= (tests/isel/rocmbench.cmake)")
add_custom_target(rocm_bench
    COMMAND ${CMAKE_COMMAND} ${xspe_rocm_bench_args} "-DINPUT=${xspe_rocm_bench_input}" ${XSPE_ROCM_BENCH_ARGS}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rocmbench -P ${CMAKE_CURRENT_LIST_DIR}/rocmbench.cmake
    DEPENDS ctil VERBATIM USES_TERMINAL)
add_test(NAME isel_sm53rdna_bench
    COMMAND ${CMAKE_COMMAND} ${xspe_rocm_bench_args} "-DINPUT=${xspe_rocm_bench_input}" -DINVOCATIONS=128 -DLENGTH=64
        -DITERS=4 -DROUNDS=2 -DPASSES=2 -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rocmbench_small -P ${CMAKE_CURRENT_LIST_DIR}/rocmbench.cmake)
set_tests_properties(isel_sm53rdna_bench PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 1800)
# SM86's writes that are the same in each lane of a warp (the Switch 2 plan's H2): the generic front's
# guest-uniform-value-p on the effects of the uniform datapath's forms, from the description alone
xspe_eval_test(isel_sm86uni ${XSPE_CORE} ${XSPE_NVSASS_SM86} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/sm86uni.lisp)
# SM86 integer, uniform and float instructions solved onto SPIR-V scalar/float tiles, plus spirv-val and Vulkan GPU differential tests
set(sm86spv_lisp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVSASS_SM86} ${XSPE_SPIRV} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV})
xspe_eval_test(isel_sm86spv ${sm86spv_lisp} ${PROJECT_SOURCE_DIR}/src/isel/gpuxl.lisp ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sm86spv.lisp)
xspe_ctil_opts(TESTS isel_sm86spv OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm86spv PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# SM86 binary64 (FP64) SPIR-V coverage and Wave 2 module emission
xspe_eval_test(isel_sm86spv_f64 ${sm86spv_lisp} ${grvspv_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/verifyseed.lisp ${CMAKE_CURRENT_LIST_DIR}/sm86spvf64.lisp)
xspe_ctil_opts(TESTS isel_sm86spv_f64 OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm86spv_f64 PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
add_test(NAME isel_sm86spv_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_sm86spv_val.rsp -DVAL=${XSPE_SPIRV_VAL} -DSPV_ENV=vulkan1.2
        "-DINPUT=${sm86spv_lisp};${grvspv_xl_lisp};${CMAKE_CURRENT_LIST_DIR}/sm86xl.lisp;${CMAKE_CURRENT_LIST_DIR}/sm86gpu.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm86val -P ${CMAKE_CURRENT_LIST_DIR}/usseval.cmake)
xspe_ctil_opts(TESTS isel_sm86spv_val OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm86spv_val PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME isel_sm86spv_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_sm86spv_gpu.rsp ${XSPE_VK_PINNED_CC_ARG}
            -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${sm86spv_lisp};${grvspv_xl_lisp};${CMAKE_CURRENT_LIST_DIR}/sm86xl.lisp;${CMAKE_CURRENT_LIST_DIR}/sm86gpu.lisp"
            -DRUNNER=${CMAKE_CURRENT_LIST_DIR}/gpurun.c -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm86gpu
            -P ${CMAKE_CURRENT_LIST_DIR}/rsxgpu.cmake)
    xspe_ctil_opts(TESTS isel_sm86spv_gpu OPTS --workers ${XSPE_CTIL_WORKERS})
    set_tests_properties(isel_sm86spv_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# SM86 -> SPIR-V translator core (src/isel/guest-sm86.lisp, DEFINE-SM86-TRANSLATOR): SPH v4 vertex/dual-VS/fragment interfaces,
# combined modifiers, bindless handle tracking, and runtime refusals, validated through spirv-val
set(sm86spv_core_lisp ${sm86spv_lisp} ${grvspv_xl_lisp} ${PROJECT_SOURCE_DIR}/src/isel/guest-sm86.lisp)
add_test(NAME isel_sm86spv_core_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_sm86spv_core_val.rsp -DVAL=${XSPE_SPIRV_VAL} -DSPV_ENV=vulkan1.2
        "-DINPUT=${sm86spv_core_lisp};${CMAKE_CURRENT_LIST_DIR}/sm86spvcore.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/sm86coreval -P ${CMAKE_CURRENT_LIST_DIR}/usseval.cmake)
xspe_ctil_opts(TESTS isel_sm86spv_core_val OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm86spv_core_val PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# the same SM86 declaration as DXIL (guest-sm86.lisp, DEFINE-SM86-TRANSLATOR :ir :dxil: the Switch 2's Direct3D 12
# translator): compute programs translated and checked as DXBC containers, one refusal
xspe_eval_test(isel_sm86dxil_xl ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVSASS_SM86} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL}
    ${grvdxil_xl_lisp} ${PROJECT_SOURCE_DIR}/src/isel/guest-sm86.lisp ${CMAKE_CURRENT_LIST_DIR}/sm86dxilxl.lisp)
xspe_ctil_opts(TESTS isel_sm86dxil_xl OPTS --workers ${XSPE_CTIL_WORKERS})
set_tests_properties(isel_sm86dxil_xl PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
# a pair's plan search past its limit stops, the pair and the limit said, where a build would seem
# to hang (src/isel/front.lisp, pair-search)
xspe_eval_test(isel_pairsearch ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/pairsearch.lisp)
# its golden file is the search's own error: in workers the error comes through WORKER-MAP, with the
# instruction of the worker that met the limit first, which changes from run to run
xspe_ctil_opts(TESTS isel_pairsearch OPTS --workers 1)
# the same limit in 4 workers: the search stops, and the error names the work, an instruction and the limit
add_test(NAME isel_pairsearchw
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_pairsearchw.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${XSPE_ISEL_SPUX86} ${CMAKE_CURRENT_LIST_DIR}/pairsearch.lisp)
set_tests_properties(isel_pairsearchw PROPERTIES
    PASS_REGULAR_EXPRESSION "the spu plan search: [a-z0-9]+, in one of 4 workers, failed: [^\n]*search ran past its limit of 0 s"
    FAIL_REGULAR_EXPRESSION "not reached")
xspe_ctil_opts(TESTS isel_pairsearchw OPTS --workers 4)
# SPU-X86-TILINGS-OF through a search cache of its own: an instruction list asked twice in one evaluation is
# searched once, and the next evaluation on the same inputs searches none (tests/isel/spucache.cmake); each run
# evaluates, with no run cache (-DRUN_CACHE=OFF)
add_test(NAME isel_spucache
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_spucache.rsp
        "-DINPUT=${XSPE_CORE};${XSPE_SPU};${XSPE_X86};${XSPE_ISEL_CORE};${XSPE_ISEL_X86};${XSPE_ISEL_SPUX86};${CMAKE_CURRENT_LIST_DIR}/spucache.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/spucache -P ${CMAKE_CURRENT_LIST_DIR}/spucache.cmake)
# an auto pair's plans kept per instruction (KEYED-PLANS, ctil's %FORM-DIGEST): an edit of one DEFINSN searches
# that one again, an edit of a helper or of a solver file every one (tests/isel/keyplans.cmake)
add_test(NAME isel_keyplans
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_keyplans.rsp
        "-DHEAD=${XSPE_CORE};${XSPE_X86};${XSPE_ISEL_CORE};${XSPE_ISEL_X86}" -DGUEST=${CMAKE_CURRENT_LIST_DIR}/keyguest.lisp
        -DMAIN=${CMAKE_CURRENT_LIST_DIR}/keyplans.lisp -DSTOP=${CMAKE_CURRENT_LIST_DIR}/keystop.lisp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/keyplans
        -P ${CMAKE_CURRENT_LIST_DIR}/keyplans.cmake)
# the MCA price of a plan holding a subplan many times (x86.lisp, X86-PLAN-COST): the tree's, had walking the
# shared subplans once (an SPU single's FPSCR flags: 63 nodes, 2466 as a tree)
xspe_eval_test(isel_plancost ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/plancost.lisp)
# the float exact cases (src/isel/fexact.lisp): facts, conditions, sampled checks in every mode,
# and the prover's float questions
xspe_eval_test(isel_fexact ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/fexact.lisp)
# A64's scalar FP on x86-64 through the NaN rule its float mode declares (src/isel/fnan.lisp), in an hle build
xspe_eval_test(isel_fnan ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/isa/spu/hlebuild.lisp ${XSPE_A64_EL0} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/fnan.lisp)
set_tests_properties(isel_fnan PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_fnan OPTS --workers ${XSPE_CTIL_WORKERS})
# an IEEE operation's flags word (src/isel/fpflags.lisp): x86-64's flag tiles, MXCSR's flags after a scalar float
# form (src/isel/x86flags.lisp), the prover's facts of a flags word, and a guest's spelled from a flag tile
xspe_eval_test(isel_fpflags ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${CMAKE_CURRENT_LIST_DIR}/fpflags.lisp)
# IEEE 754 binary32 primitives lowered to pure integer tile plans on hosts without IEEE float tiles
# (src/isel/softf.lisp): integer-only RV64I (64-bit) and CDC 6600 (60-bit ones'-complement), SAT-proved
# host integer bases, bit-for-bit exact against core/float.lisp across edge cases and rounding modes
xspe_cdc60_files(isel_softf_c60 "cdc6600" ON)
xspe_eval_test(isel_softf ${XSPE_CORE} ${XSPE_RV64} ${isel_softf_c60} ${XSPE_X86} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_SOFTF} ${XSPE_ISEL_RV64} ${XSPE_ISEL_C60} ${XSPE_ISEL_X86} ${isel_x86_tiles} ${CMAKE_CURRENT_LIST_DIR}/softf.lisp)
# what the cover knows of an exact expression's width, and the widths a choice's test gives to what
# its branches read (match.lisp's UWIDTH, tile.lisp's CONST-RANGE, TEST-RANGES, RANGE-ASSUME)
xspe_eval_test(isel_ranges ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/ranges.lisp)
# SPU single precision on x86-64 in a PS3 build (hle, its default isel switches): the count of every
# instruction covered there, the float coverings proved, each plan run by the x86 model on edge operands
# against the interpreter
xspe_eval_test(isel_spux86f ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/ps3build.lisp ${XSPE_SPU}
    ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${CMAKE_CURRENT_LIST_DIR}/x86model.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spux86f.lisp)
# the SPU's double-precision arithmetic with the FPSCR's flags kept (no build model): the covers the flags
# need, the plans with samples and proofs, mutants refuted; the same plans as isel_spux86's, searched alone
xspe_eval_test(isel_spudflags ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/spudflags.lisp)
# SAT-proved SPU FESD and FRDS lowering to x86-64 (100% SPU ISA coverage)
xspe_eval_test(isel_spufcvt ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/spufcvt.lisp)
set_tests_properties(isel_spudflags PROPERTIES
    PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_spudflags OPTS --workers ${XSPE_CTIL_WORKERS})
# the SPU's searches over the whole table run up to 1793 s on the slowest host measured: an hour
# each, whatever a run's global --timeout
set_tests_properties(isel_spux86 isel_spux86l isel_spux86f PROPERTIES TIMEOUT 3600)
# ... in XSPE_CTIL_WORKERS workers, each test taking as many of ctest's jobs (the plans are the same with any
# count: isel_workers), and so are their proofs and samples, an instruction a worker. One of isel_spux86f's
# float proofs takes up to two minutes: labelled slow
set_tests_properties(isel_spux86 isel_spux86l isel_spux86f PROPERTIES
    PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_spux86 isel_spux86l isel_spux86f OPTS --workers ${XSPE_CTIL_WORKERS})
set_property(TEST isel_spux86f APPEND PROPERTY LABELS slow)
# a host form whose immediate picks its function, the immediate solved as a hole (port.lisp, PORT-IMM-IMPROVE):
# VPTERNLOGD on the SPU's bitwise instructions, each immediate against the SDM's table, and an offer not kept
xspe_eval_test(isel_immholes ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/x86model.lisp ${CMAKE_CURRENT_LIST_DIR}/immholes.lisp)
set_tests_properties(isel_immholes PROPERTIES TIMEOUT 3600
    PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_immholes OPTS --workers ${XSPE_CTIL_WORKERS})
# an SPU instruction's plan the same whatever the search did before it (tile.lisp, *cover-scratch*)
xspe_eval_test(isel_coverord ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/coverord.lisp)
# a cover with its own memo table, inside another cover: it does not read the covers that met a cycle there
xspe_eval_test(isel_covermem ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/covermem.lisp)
# ... nor, made while a failure of that cover is covered again, a plan other than its plan alone
xspe_eval_test(isel_coverreval ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/coverreval.lisp)
# two writes of one instruction that compute the same take one form of it
xspe_eval_test(isel_oneform ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${CMAKE_CURRENT_LIST_DIR}/oneform.lisp)
# the SPU's plans searched in 4 workers (src/core/worker.lisp) the same, byte for byte, as in one process
xspe_eval_test(isel_workers ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${CMAKE_CURRENT_LIST_DIR}/workers.lisp)
xspe_ctil_opts(TESTS isel_workers OPTS --workers 4)
# ... and the checks on samples and the proofs of their plans the same in 4 workers as in one process
xspe_eval_test(isel_proofworkers ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_SPUX86} ${CMAKE_CURRENT_LIST_DIR}/proofworkers.lisp)
set_tests_properties(isel_proofworkers PROPERTIES PROCESSORS 4)
xspe_ctil_opts(TESTS isel_proofworkers OPTS --workers 4)
# SPIR-V -> gen 9 EU (XSPE_GPU=i915) through grv: SPIR-V's integer operations on grv's kinds (grvop.lisp), the
# kinds on the EU's forms (grvrules.lisp, the i915 back end's table), each plan proved by SAT
if(DEFINED XSPE_ISEL_I915)
    xspe_eval_test(isel_spvi915 ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_I915_CFL} ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_I915} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/spvi915.lisp)
endif()
# grv's node kinds and two-node fusions on gen 9's EU forms, each plan proved by SAT (src/isel/grvrules.lisp):
# what the kit's build writes for the i915 back end (cmake/grvi915.lisp)
if(DEFINED XSPE_ISEL_I915)
    xspe_eval_test(isel_grvi915 ${XSPE_CORE} ${XSPE_I915_CFL} ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_I915} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp
        ${PROJECT_SOURCE_DIR}/cmake/grvi915.lisp)
    xspe_eval_test(isel_grvi915_unsafe ${XSPE_CORE} ${XSPE_I915_CFL}
        ${PROJECT_SOURCE_DIR}/src/isa/i915/euenc.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/eusem.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/i915/euexec.lisp ${PROJECT_SOURCE_DIR}/src/isa/i915/gpgpu.lisp
        ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_FMODEL_UNSAFE}
        ${PROJECT_SOURCE_DIR}/src/core/grv.lisp ${PROJECT_SOURCE_DIR}/src/core/grvexp.lisp
        ${PROJECT_SOURCE_DIR}/src/core/grvpass.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvi915.lisp
        ${CMAKE_CURRENT_LIST_DIR}/grvi915unsafe.lisp)
endif()
# SPIR-V <-> CUDA/PTX through grv (grvop.lisp; grvcuda.lisp and grvspv.lisp)
# grv's minimal CUDA/PTX back end (src/isel/grvcuda.lisp): each kind's plan on PTX's forms proved (cmake/grvcuda.lisp,
# the exact float model), straight-line graphs compiled to PTX modules
set(grvcuda_plans ${CMAKE_CURRENT_BINARY_DIR}/grvcudapl.lisp)
set(grvcuda_plans_in ${XSPE_CORE} ${XSPE_CUDA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CUDA} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvcuda.lisp)
add_custom_command(OUTPUT ${grvcuda_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvcuda_plans_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvcuda.lisp -DOUT=${grvcuda_plans}
        ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${grvcuda_plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvcuda.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    COMMENT "isel: grv's plans on CUDA/PTX, the exact float model"
    VERBATIM)
add_custom_target(grvcuda_plans ALL DEPENDS ${grvcuda_plans})
set(grvcuda_grv ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvcuda.lisp
    ${grvcuda_plans} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp)
xspe_eval_test(isel_grvcuda ${XSPE_CORE} ${XSPE_CUDA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CUDA} ${grvcuda_grv}
    ${CMAKE_CURRENT_LIST_DIR}/grvcuda.lisp)
# SPIR-V -> CUDA/PTX through grv: each SPIR-V operation's plan on grv's kinds (grvop.lisp), lowered by grvcuda.lisp
xspe_eval_test(isel_spvcuda ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_CUDA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${XSPE_ISEL_CUDA} ${grvcuda_grv} ${CMAKE_CURRENT_LIST_DIR}/spvcuda.lisp)
# CUDA/PTX -> SPIR-V through grv: each PTX operation's plan on grv's kinds (src/isel/grvop.lisp), lowered by grvspv.lisp
xspe_eval_test(isel_cudaspv ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_CUDA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${XSPE_ISEL_CUDA} ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvspv_plans_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/cudaspv.lisp)

# SPIR-V <-> DXIL through grv: each operation's plan on grv's kinds (src/isel/grvop.lisp), lowered by grvdxil.lisp
# (SPIR-V -> DXIL) and grvspv.lisp (DXIL -> SPIR-V); DXBC+DXIL and SPIR-V validation
set(spvdxil_grv ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxil.lisp
    ${grvdxil_plans_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp)
xspe_eval_test(isel_spvdxil ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${XSPE_ISEL_DXIL} ${spvdxil_grv} ${CMAKE_CURRENT_LIST_DIR}/spvdxil.lisp)
# DXIL -> SPIR-V through grv: each DXIL operation's plan on grv's kinds (src/isel/grvop.lisp), lowered by grvspv.lisp
set(dxilspv_grv ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvspv_plans_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp)
xspe_eval_test(isel_dxilspv ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${XSPE_ISEL_DXIL} ${dxilspv_grv} ${CMAKE_CURRENT_LIST_DIR}/dxilspv.lisp)
find_program(XSPE_DXC_ISEL dxc HINTS "C:/VulkanSDK/1.4.341.1/Bin" "$ENV{VULKAN_SDK}/Bin")
set(isel_dxilval_target "")
set(isel_dxil_dll "")
if(TARGET dxilval)
    set(isel_dxilval_target $<TARGET_FILE:dxilval>)
    file(GLOB isel_dxil_dlls "C:/Program Files (x86)/Windows Kits/10/bin/*/x64/dxil.dll")
    list(SORT isel_dxil_dlls ORDER DESCENDING)
    if(isel_dxil_dlls)
        list(GET isel_dxil_dlls 0 isel_dxil_dll)
    endif()
endif()
add_test(NAME isel_spvdxil_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_spvdxil_val.rsp -DDXC=${XSPE_DXC_ISEL}
        -DDXILVAL=${isel_dxilval_target} -DDXIL_DLL=${isel_dxil_dll}
        "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_DXIL};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_DXIL};${spvdxil_grv};${CMAKE_CURRENT_LIST_DIR}/spvdxil.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/spvdxil
        -DEXPECTED=${XSPE_GOLDEN_DIR}/isel_spvdxil_val.dxo
        -DACCEPT=${XSPE_ACCEPT} -P ${CMAKE_CURRENT_LIST_DIR}/spvdxilval.cmake)
set_tests_properties(isel_spvdxil_val PROPERTIES LABELS golden)
# DXIL -> RDNA 2 through grv: each DXIL operation's plan on grv's kinds (src/isel/grvop.lisp), lowered by grvrdna.lisp
set(dxilrdna_grv ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp)
set(xspe_dxilrdna_lisp ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_RDNA_GFX1030} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_DXIL} ${dxilrdna_grv})
xspe_eval_test(isel_dxilrdna ${xspe_dxilrdna_lisp} ${CMAKE_CURRENT_LIST_DIR}/dxilrdna.lisp)
# the same kernels read back by llvm-mc (gfx1030): another assembler's text, not our decoder's
find_program(XSPE_LLVM_MC NAMES llvm-mc llvm-mc19)
add_test(NAME isel_dxilrdna_llvm
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_dxilrdna_llvm.rsp -DLLVM_MC=${XSPE_LLVM_MC} -DMCPU=gfx1030
        "-DINPUT=${xspe_dxilrdna_lisp};${CMAKE_CURRENT_LIST_DIR}/dxilrdnallvm.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_dxilrdna_llvm ${xspe_golden_args}
        -DEXPECTED=${PROJECT_SOURCE_DIR}/tests/golden/isel_dxilrdna_llvm.out
        -P ${CMAKE_CURRENT_LIST_DIR}/dxilrdnallvm.cmake)
set_tests_properties(isel_dxilrdna_llvm PROPERTIES LABELS golden SKIP_REGULAR_EXPRESSION "SKIP: ")
# Direct3D 12 (src/isa/dx12/stream.lisp) -> RDNA 2 on the raw amdgpu host (src/present/amframe.lisp + grvrdna)
# against the reference kmd: the clears' packing and fills, a DXIL dispatch's IB, the draws refused
xspe_eval_test(dx12rdna_trace ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DXIL} ${XSPE_DX12} ${XSPE_RDNA_GFX1036} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_DXIL} ${dxilrdna_grv} ${PROJECT_SOURCE_DIR}/src/present/ampkg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12rdna.lisp)
# Direct3D 12 as a guest (cmake/guests.cmake): a machine that names dx12 (the Xbox Series, a Windows API layer)
# gets DXIL before it, and on Vulkan and on amdgpu its two pairs
add_test(NAME isel_dx12_guest COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -P ${CMAKE_CURRENT_LIST_DIR}/dx12guest.cmake)
# the same on the device (not a ctest): build the target dx12rdna_dev, run build/tests/dx12rdna_dev
# (src/isa/rdna/README.md, "Direct3D 12 on the raw AMD host")
set(xspe_dx12rdna_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
set(xspe_dx12rdna_dev_lisp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_DXIL} ${XSPE_DX12} ${XSPE_RDNA_GFX1036} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_DXIL} ${dxilrdna_grv} ${PROJECT_SOURCE_DIR}/src/present/ampkg.lisp
    ${PROJECT_SOURCE_DIR}/src/present/vdhosts.lisp ${PROJECT_SOURCE_DIR}/src/present/amframe.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12rdnadev.lisp)
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/dx12rdna_dev.c
    COMMAND ctil --emit ${CMAKE_CURRENT_BINARY_DIR}/dx12rdna_dev.c --prefix ${XSPE_PREFIX} -R unix,amdgpu,screen
        ${xspe_dx12rdna_dev_lisp}
    DEPENDS ctil ${xspe_dx12rdna_dev_lisp}
    COMMENT "the D3D12 -> RDNA device run's C")
add_executable(dx12rdna_dev EXCLUDE_FROM_ALL ${CMAKE_CURRENT_BINARY_DIR}/dx12rdna_dev.c
    ${xspe_dx12rdna_rt}/unix/unix.c ${xspe_dx12rdna_rt}/unix/media.c ${xspe_dx12rdna_rt}/unix/oss.c
    ${xspe_dx12rdna_rt}/amdgpu/amdgpu.c ${xspe_dx12rdna_rt}/screen/screen.c)
target_include_directories(dx12rdna_dev PRIVATE ${xspe_dx12rdna_rt}/common ${xspe_dx12rdna_rt}/unix
    ${xspe_dx12rdna_rt}/amdgpu ${xspe_dx12rdna_rt}/screen)
target_compile_definitions(dx12rdna_dev PRIVATE CTIL_PREFIX=${XSPE_PREFIX} CTIL_SDL3_NO_VULKAN _POSIX_C_SOURCE=200809L)
target_compile_options(dx12rdna_dev PRIVATE -w)
target_link_libraries(dx12rdna_dev PRIVATE m pthread)
add_test(NAME isel_dxilspv_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_dxilspv_val.rsp -DVAL=${XSPE_SPIRV_VAL}
        "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_DXIL};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_DXIL};${dxilspv_grv};${CMAKE_CURRENT_LIST_DIR}/dxilspv.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dxilspv
        -DEXPECTED=${XSPE_GOLDEN_DIR}/isel_dxilspv_val.spv
        -DACCEPT=${XSPE_ACCEPT} -P ${CMAKE_CURRENT_LIST_DIR}/dxilspvval.cmake)
set_tests_properties(isel_dxilspv_val PROPERTIES LABELS golden)

# SM89 <-> SM89: identity pair covering, verification, and SAT proofs
xspe_eval_test(isel_sm89tiles ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89}
    ${CMAKE_CURRENT_LIST_DIR}/sm89tiles.lisp)
xspe_eval_test(isel_sm89 ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89}
    ${CMAKE_CURRENT_LIST_DIR}/sm89.lisp)
xspe_eval_test(isel_prove_sm89 ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89}
    ${CMAKE_CURRENT_LIST_DIR}/provesm89.lisp)
xspe_eval_test(isel_grvsm89_opt ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp ${grvnv_plans} ${CMAKE_CURRENT_LIST_DIR}/grvsm89opt.lisp)

# CUDA/PTX <-> SM89 through grv (grvop.lisp lift; grvnv.lisp and grvcuda.lisp lowering)
xspe_eval_test(isel_cudasm89 ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_CUDA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89}
    ${XSPE_ISEL_CUDA} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp ${grvnv_plans}
    ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${CMAKE_CURRENT_LIST_DIR}/cudasm89.lisp)
xspe_eval_test(isel_sm89cuda ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_CUDA} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89}
    ${XSPE_ISEL_CUDA} ${grvcuda_grv} ${CMAKE_CURRENT_LIST_DIR}/sm89cuda.lisp)

# Bidirectional Vulkan <-> DX12 lowering: guest-agnostic present/{dx12gfx,vkgfx} + grv (grvop.lisp, grvdxil.lisp, grvspv.lisp)
xspe_eval_test(vkdx12_trace ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_SPIRV} ${XSPE_DXIL} ${XSPE_VK} ${XSPE_DX12}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_DXIL} ${spvdxil_grv}
    ${XSPE_PRESENT_DX12} ${CMAKE_CURRENT_LIST_DIR}/vkdx12.lisp)
if(WIN32)
    add_test(NAME vk_to_dx12_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/vk_to_dx12_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/lib/surface.lisp;${XSPE_SPIRV};${XSPE_DXIL};${XSPE_VK};${XSPE_DX12};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_DXIL};${spvdxil_grv};${XSPE_PRESENT_DX12};${CMAKE_CURRENT_LIST_DIR}/vkdx12gpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/vk_to_dx12_gpu.out
            -DACCEPT=${XSPE_ACCEPT} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/vk_to_dx12_gpu
            -P ${PROJECT_SOURCE_DIR}/tests/present/dx12gpu.cmake)
    set_tests_properties(vk_to_dx12_gpu PROPERTIES LABELS golden RUN_SERIAL TRUE)
endif()
xspe_eval_test(dx12vk_trace ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/surface.lisp ${XSPE_SPIRV} ${XSPE_DXIL} ${XSPE_VK} ${XSPE_DX12}
    ${XSPE_PRESENT_VK} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_DXIL}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dx12vk.lisp)
if(XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    add_test(NAME dx12_to_vk_gpu
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/dx12_to_vk_gpu.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/lib/surface.lisp;${XSPE_SPIRV};${XSPE_DXIL};${XSPE_VK};${XSPE_DX12};${XSPE_PRESENT_VK};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_DXIL};${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp;${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp;${CMAKE_CURRENT_LIST_DIR}/dx12vkgpu.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/dx12_to_vk_gpu.out
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dx12_to_vk_gpu -DVALIDATE=ON
            -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(dx12_to_vk_gpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
# NV2A vertex programs (the Xbox's) -> grv -> SPIR-V (src/isel/guest-nv2a.lisp + src/isel/grvspv.lisp):
# every lane-mapped op against the NV2A's semantics
set(nv2aspv_lisp ${XSPE_CORE} ${XSPE_NV2A} ${XSPE_SPIRV} ${XSPE_VK_PINNED} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp ${grvspv_plans_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp ${XSPE_ISEL_NV2A})
xspe_eval_test(isel_nv2aspv ${nv2aspv_lisp} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${CMAKE_CURRENT_LIST_DIR}/nv2aspv.lisp)

# SPIR-V <-> DXBC SM 5.0/5.1 through grv (grvop.lisp; grvdxbc.lisp and grvspv.lisp): DXBC and SPIR-V validation
# grv's minimal DXBC back end (src/isel/grvdxbc.lisp): each kind's plan on DXBC's forms proved (cmake/grvdxbc.lisp,
# the exact float model), straight-line graphs compiled and the containers read back by isa.dxbc's decoder
set(grvdxbc_plans ${CMAKE_CURRENT_BINARY_DIR}/grvdxbcpl.lisp)
set(grvdxbc_plans_in ${XSPE_CORE} ${XSPE_DXBC} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXBC} ${grvspv_grv_exact}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrules.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxbc.lisp)
add_custom_command(OUTPUT ${grvdxbc_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${grvdxbc_plans_in}"
        -DSCRIPT=${PROJECT_SOURCE_DIR}/cmake/grvdxbc.lisp -DOUT=${grvdxbc_plans}
        ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${grvdxbc_plans_in} ${PROJECT_SOURCE_DIR}/cmake/grvdxbc.lisp ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    COMMENT "isel: grv's plans on DXBC, the exact float model"
    VERBATIM)
add_custom_target(grvdxbc_plans ALL DEPENDS ${grvdxbc_plans})
set(spvdxbc_grv ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvdxbc.lisp
    ${grvdxbc_plans} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp)
xspe_eval_test(isel_grvdxbc ${XSPE_CORE} ${XSPE_DXBC} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXBC} ${spvdxbc_grv}
    ${CMAKE_CURRENT_LIST_DIR}/grvdxbc.lisp)
# SPIR-V -> DXBC through grv: each SPIR-V operation's plan on grv's kinds (grvop.lisp), lowered by grvdxbc.lisp
xspe_eval_test(isel_spvdxbc ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_DXBC} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${XSPE_ISEL_DXBC} ${spvdxbc_grv} ${CMAKE_CURRENT_LIST_DIR}/spvdxbc.lisp)
# DXBC -> SPIR-V through grv: each DXBC operation's plan on grv's kinds (src/isel/grvop.lisp), lowered by grvspv.lisp
set(dxbcspv_grv ${grvspv_grv_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvspv.lisp
    ${grvspv_plans_exact} ${PROJECT_SOURCE_DIR}/src/isel/grvop.lisp)
xspe_eval_test(isel_dxbcspv ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_DXBC} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${XSPE_ISEL_DXBC} ${dxbcspv_grv} ${CMAKE_CURRENT_LIST_DIR}/dxbcspv.lisp)
set(isel_dxbcval_target "")
set(isel_dxbc_dll "")
if(TARGET dxbcval)
    set(isel_dxbcval_target $<TARGET_FILE:dxbcval>)
    file(GLOB isel_dxbc_dlls "C:/Program Files (x86)/Windows Kits/10/bin/*/x64/d3dcompiler_47.dll")
    list(SORT isel_dxbc_dlls ORDER DESCENDING)
    if(isel_dxbc_dlls)
        list(GET isel_dxbc_dlls 0 isel_dxbc_dll)
    elseif(EXISTS "C:/Windows/System32/d3dcompiler_47.dll")
        set(isel_dxbc_dll "C:/Windows/System32/d3dcompiler_47.dll")
    endif()
endif()
add_test(NAME isel_spvdxbc_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_spvdxbc_val.rsp -DFXC=${XSPE_FXC}
        -DDXBCVAL=${isel_dxbcval_target} -DDXBC_DLL=${isel_dxbc_dll}
        "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_DXBC};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_DXBC};${spvdxbc_grv};${CMAKE_CURRENT_LIST_DIR}/spvdxbc.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/spvdxbc
        -DEXPECTED=${XSPE_GOLDEN_DIR}/isel_spvdxbc_val.dxbc
        -DACCEPT=${XSPE_ACCEPT} -P ${CMAKE_CURRENT_LIST_DIR}/spvdxbcval.cmake)
set_tests_properties(isel_spvdxbc_val PROPERTIES LABELS golden)
add_test(NAME isel_dxbcspv_val
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} ${XSPE_CC_ARG} -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_dxbcspv_val.rsp -DVAL=${XSPE_SPIRV_VAL}
        "-DINPUT=${XSPE_CORE};${XSPE_SPIRV};${XSPE_DXBC};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_DXBC};${dxbcspv_grv};${CMAKE_CURRENT_LIST_DIR}/dxbcspv.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/dxbcspv
        -DEXPECTED=${XSPE_GOLDEN_DIR}/isel_dxbcspv_val.spv
        -DACCEPT=${XSPE_ACCEPT} -P ${CMAKE_CURRENT_LIST_DIR}/dxbcspvval.cmake)
set_tests_properties(isel_dxbcspv_val PROPERTIES LABELS golden)
# host APIs as command ISAs (src/isel/hostisa.lisp, docs/hostisa.md): the x11_xcb + software rasterizer frame's
# choices priced and its table emitted, and fiber switches' code forms on five host CPUs. The frame loop that
# runs the table on Xvfb is tests/hostisa/run.sh (not a ctest: it measures)
xspe_eval_test(isel_hostisa ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${XSPE_ISEL_HOSTISA}
    ${PROJECT_SOURCE_DIR}/src/hostisa/cpu.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/platform/unix.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/sw.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/window/x11_xcb.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/vk.lisp
    ${PROJECT_SOURCE_DIR}/tests/hostisa/x11.lisp)
# a back end's choices between its ways (HOSTISA-CHOOSE) on wayland_raw's table, for four builds' facts, and on
# wayland_lease's, which extends it
xspe_eval_test(isel_hostisa_choose ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${XSPE_ISEL_HOSTISA} ${PROJECT_SOURCE_DIR}/src/hostisa/window/wayland_raw.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/window/wayland_lease.lisp
    ${PROJECT_SOURCE_DIR}/tests/hostisa/choose.lisp)
# DXGI copy-vs-direct present pricing and vblank anchor selection (src/hostisa/gpu/dx12.lisp)
xspe_eval_test(isel_hostisa_dxgi ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${XSPE_ISEL_HOSTISA} ${PROJECT_SOURCE_DIR}/src/hostisa/cpu.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/win32.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/dx12.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hostisa_dxgi.lisp)
# the Vulkan present's frame as the kit makes it (src/hostisa/gpu/vk.lisp, cmake/hostisa-kit.lisp): its vblank source
# held to four builds' facts (present_wait, lavapipe's, spec, dynamic), and its two paths (copied, direct) priced by
# lavapipe's measures
xspe_eval_test(isel_hostisa_vkpath ${XSPE_CORE} ${XSPE_VK} ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/mesa/lavapipe.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${XSPE_ISEL_HOSTISA}
    ${PROJECT_SOURCE_DIR}/src/hostisa/cpu.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/platform/unix.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/vk.lisp ${PROJECT_SOURCE_DIR}/tests/hostisa/vkpath.lisp)
# The PS2 vector units' upper instructions on x86-64 (src/isel/vux86.lisp): the auto pair, every
# instruction searched, sampled and proved, the search in parts by the fixture isel_vux86_search
# (tests/rec/tests.cmake, tests/rec/vuplans.lisp), whose files these are up to the test's own
set(isel_vu_search_lisp ${XSPE_CORE} ${isel_eebus} ${XSPE_VU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_VUX86} ${PROJECT_SOURCE_DIR}/tests/rec/vuplans.lisp)
xspe_eval_test(isel_vux86 ${isel_vu_search_lisp} ${CMAKE_CURRENT_LIST_DIR}/vux86.lisp)
set_tests_properties(isel_vux86 PROPERTIES TIMEOUT 3600
    PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS isel_vux86 OPTS --workers ${XSPE_CTIL_WORKERS})
set_property(TEST isel_vux86 APPEND PROPERTY LABELS slow)
# VU upper front-equivalence proofs (PROVE-SAME bitvector/mask/flag/broadcast identities,
# static-split/x86vec checks, and bit-exact float/lane boundary & random samples against old semantics)
add_test(NAME isel_vufront COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/isel_vufront.rsp --eval ${xspe_ctil_cache_args}
    ${XSPE_CORE} ${isel_eebus} ${XSPE_VU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_VUX86}
    ${CMAKE_CURRENT_LIST_DIR}/vufront.lisp)
set_tests_properties(isel_vufront PROPERTIES PASS_REGULAR_EXPRESSION "PASS: vufront")
# which cases of an instruction have a plan, by its fields, for a few whose plans depend on what is known of a lane's sign
xspe_eval_test(isel_casesplanned_vu ${XSPE_CORE} ${isel_eebus} ${XSPE_VU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_VUX86} ${CMAKE_CURRENT_LIST_DIR}/casesplanned.lisp)
xspe_eval_test(isel_casesplanned_a64 ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_A64X86} ${CMAKE_CURRENT_LIST_DIR}/casesplanned.lisp)
# Backend-neutral Maxwell 3D -> core:gfx state sync, operations, and interface helpers (src/isel/mxgfx.lisp)
xspe_eval_test(isel_mxgfx ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${PROJECT_SOURCE_DIR}/src/isel/mxgfx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mxgfx.lisp)
# Shared GPU host view (src/isel/host-gpu.lisp): dynamic dpb lowering and :unsafe-gated RM/RP/RZ -> RNE relaxation
xspe_eval_test(isel_hostgpu ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_NVSASS_SM53}
    ${XSPE_SPIRV} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV}
    ${PROJECT_SOURCE_DIR}/src/isel/dxil.lisp ${CMAKE_CURRENT_LIST_DIR}/hostgpu.lisp)
# a bindless handle traced back through SM53 programs by the tracker made from the description
# (src/isel/handles.lisp, as src/sys/nx/gpuvk-sm53.lisp makes it)
xspe_eval_test(isel_handles ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_NVSASS_SM53} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/isel/struct.lisp ${CMAKE_CURRENT_LIST_DIR}/handles.lisp)
# Multi-file guest-register placement solver (Gaps 9 & 10) and per-instruction register classes with
# zero-cost renaming (Gap 13) across CDC 6600, PowerPC/Cell PPU, A64 and x86-64 (src/isel/regclass.lisp)
xspe_eval_test(isel_regclass ${XSPE_CORE} ${isel_c60_6600} ${isel_ppc_cell} ${XSPE_A64_EL0}
    ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/isel/regclass.lisp ${CMAKE_CURRENT_LIST_DIR}/regclass.lisp)
# Parallel-unit scoreboard cycle model and block-level constant hoisting cost model (Gap 14) across
# CDC 6600, PowerPC/Cell PPU and x86-64 (src/isel/scoreboard.lisp)
xspe_eval_test(isel_scoreboard ${XSPE_CORE} ${isel_c60_6600} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/isel/scoreboard.lisp ${CMAKE_CURRENT_LIST_DIR}/scoreboard.lisp)
# Universal carry-chain and double-width shift tile derivation + wide-limb fusion (src/isel/carrysh.lisp):
# SAT-proved across IA-32 (i486), x86-64, A64, PowerPC/Cell PPU, RV64 and CDC 6600
i386_files(isel_carrysh_i386 i486 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
list(REMOVE_ITEM isel_carrysh_i386 ${XSPE_X86})
xspe_eval_test(isel_carrysh ${XSPE_CORE} ${XSPE_X86} ${isel_carrysh_i386}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
    ${isel_ppc_cell} ${XSPE_A64_EL0} ${XSPE_RV64} ${isel_c60_6600}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_A64} ${XSPE_ISEL_PPC}
    ${PROJECT_SOURCE_DIR}/src/isel/liveness.lisp ${PROJECT_SOURCE_DIR}/src/isel/flagfuse.lisp
    ${CMAKE_CURRENT_LIST_DIR}/carrysh.lisp)
# Universal lazy flags and producer-reader flag fusion (Gap 3, src/isel/flagfuse.lisp):
# SAT-proved across x86-64 -> PPU/A64/RV64/x86-64, 6502 -> CDC 6600, and A64 -> RV64
xspe_eval_test(isel_flagfuse ${XSPE_CORE} ${XSPE_X86} ${isel_m65_l} ${isel_c60_6600}
    ${isel_ppc_cell} ${XSPE_A64_EL0} ${XSPE_RV64} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/isel/liveness.lisp ${PROJECT_SOURCE_DIR}/src/isel/flagfuse.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flagfuse.lisp)
# 1-bit field bit-test splitting in core::prove-small-field-split (src/core/analysis.lisp)
xspe_eval_test(isel_provesplit ${XSPE_CORE} ${XSPE_ISEL_CORE} ${CMAKE_CURRENT_LIST_DIR}/provesplit.lisp)
# DXIL VS ISG1 live-mask filtering (gd-setup-gfx-sigs-iface) and :dxil-float-*any relax-ffma parity
xspe_eval_test(isel_grvdxil_isg1 ${XSPE_CORE} ${XSPE_DXIL} ${XSPE_ISEL_CORE} ${XSPE_ISEL_DXIL}
    ${grvdxil_xl_lisp} ${CMAKE_CURRENT_LIST_DIR}/grvdxil_isg1.lisp)
# Shared AIR GPU validation harness: the generator prints AIR MTLB libraries
# and differential cases as #xspe-file lines; tests/isa/air/val.cmake writes
# and checks the emitted modules offline (and loads them under
# MTL_DEBUG_LAYER=1 on Metal), and airgpu.cmake runs the compute cases on the
# Metal device against the integer reference words. Offline checks run with
# XSPE_WITH_METAL=OFF too.
set(isel_airgpu_lisp ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_AIR}
    ${CMAKE_CURRENT_LIST_DIR}/airgpu_util.lisp)
set(isel_airgpu_modules "selftest=cs_main=kernel;selftest_vs=vs_main=vertex")
set(isel_airval_live OFF)
if(APPLE)
    if(XSPE_WITH_METAL)
        set(isel_airval_live ON)
    endif()
endif()
add_test(NAME isel_airval
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
        -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_airval.rsp ${XSPE_CC_ARG}
        "-DLISP=${isel_airgpu_lisp}" -DGEN=${CMAKE_CURRENT_LIST_DIR}/airgpu_selftest.lisp
        "-DMODULES=${isel_airgpu_modules}" -DTESTSRC=${PROJECT_SOURCE_DIR}/tests/isa/air/airval.m
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_airval
        -DLIVE=${isel_airval_live} -DRUN_SPECS=ON "-DRUN_OK=air val ok"
        -P ${PROJECT_SOURCE_DIR}/tests/isa/air/val.cmake)
set_tests_properties(isel_airval PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
if(isel_airval_live)
    set_tests_properties(isel_airval PROPERTIES RUN_SERIAL TRUE)
endif()
add_test(NAME isel_airgpu
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
        -DCTIL_OPTS=@${xspe_ctil_optdir}/isel_airgpu.rsp ${XSPE_CC_ARG}
        "-DINPUT=${isel_airgpu_lisp};${CMAKE_CURRENT_LIST_DIR}/airgpu_selftest.lisp"
        -DTESTSRC=${CMAKE_CURRENT_LIST_DIR}/airgpurun.m
        -DLIVE=${isel_airval_live} -DSELFTEST_NEG=ON
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/isel_airgpu
        -P ${CMAKE_CURRENT_LIST_DIR}/airgpu.cmake)
set_tests_properties(isel_airgpu PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: ")
if(isel_airval_live)
    set_tests_properties(isel_airgpu PROPERTIES RUN_SERIAL TRUE)
endif()
