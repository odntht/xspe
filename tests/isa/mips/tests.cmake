# SPDX-License-Identifier: GPL-3.0-or-later
# MIPS (src/isa/mips): encodings against LLVM's and the decoder per model,
# semantics on sample values in every model, a program run by both models'
# interpreters (ctil --eval, and lowered to C), and gen/ against a fresh
# run of the generator.
set(mips_t ${CMAKE_CURRENT_LIST_DIR})
# The PS1's and the PS2's models (r3000a, r5900), a description of their own on the flat memory whatever
# XSPE_MIPS_MODELS holds (an N64 build has vr4300 and rsp alone), as the RSP's and the VR4300's below:
# the tests of those two models
xspe_mips_files(mips_ps "r3000a;r5900" OFF)
xspe_eval_test(mips_enc ${XSPE_CORE} ${mips_ps} ${mips_t}/enc.lisp)
xspe_eval_test(mips_sem ${XSPE_CORE} ${mips_ps} ${mips_t}/sem.lisp)
xspe_eval_test(mips_prog ${XSPE_CORE} ${mips_ps} ${mips_t}/prog.lisp ${mips_t}/run.lisp)
xspe_lower_test(mips ${XSPE_CORE} ${mips_ps} ${mips_t}/prog.lisp)

# the R5900's own: encodings against LLVM (MIPS III) and PCSX2's decode
# tables (every instruction with semantics), semantics on sample values
xspe_eval_test(mips_eeenc ${XSPE_CORE} ${mips_ps} ${mips_t}/pcsx2.lisp ${mips_t}/eeenc.lisp)
xspe_eval_test(mips_ee ${XSPE_CORE} ${mips_ps} ${mips_t}/ee.lisp)

# gen/opcodes.lisp against a fresh run of its generator: mips_regen (tools/isagen/sources.cmake)
# gen/vfputab.lisp against a fresh run of its generator is mips_vfpu_regen (tools/isagen/sources.cmake)

# the R3000A (the PS1's CPU): MIPS I complete, against LLVM and the manuals
xspe_eval_test(mips_enc1 ${XSPE_CORE} ${mips_ps} ${mips_t}/enc1.lisp)
xspe_eval_test(mips_sem1 ${XSPE_CORE} ${mips_ps} ${mips_t}/sem1.lisp)
if(r3000a IN_LIST XSPE_MIPS_MODELS)
    # the load delay slot: evaluated and lowered
    xspe_eval_test(mips_delay ${XSPE_CORE} ${XSPE_MIPS} ${mips_t}/delay.lisp ${mips_t}/run.lisp)
    xspe_lower_test(mips_delay ${XSPE_CORE} ${XSPE_MIPS} ${mips_t}/delay.lisp)
    # coprocessor 0: exceptions, interrupts
    xspe_eval_test(mips_cop0 ${XSPE_CORE} ${XSPE_MIPS} ${mips_t}/cop0.lisp)
    # the GTE on values from [PSXSPX]
    xspe_eval_test(mips_gte ${XSPE_CORE} ${XSPE_MIPS} ${mips_t}/gte.lisp)
endif()

# The GTE and the R3000A against an independent implementation: xps1emu (the
# PS1 emulator of xpos, its core derived from psxe), whose gte.c and cpu.c
# refcases.cmake builds on the host from XSPE_XPS1EMU_DIR into the case
# generators gtediff.c (random GTE commands) and cpudiff.c (random programs
# on its interpreter). gtediff.lisp and cpudiff.lisp run the cases through
# the description and compare, evaluated and lowered. Skipped when the
# directory has no gte.c.
set(XSPE_XPS1EMU_DIR $ENV{HOME}/xpos/src/bin/xps1emu CACHE PATH
    "xps1emu's sources (gte.c, cpu.c), the reference of the tests mips_gtediff and mips_cpudiff")
if(r3000a IN_LIST XSPE_MIPS_MODELS AND EXISTS ${XSPE_XPS1EMU_DIR}/gte.c)
    foreach(t gte cpu)
        set(cases ${CMAKE_CURRENT_BINARY_DIR}/mips/${t}cases.lisp)
        if(t STREQUAL gte)
            set(srcs ${mips_t}/gtediff.c)
            set(args 2000 1)                    # cases, seed
        else()
            set(srcs ${mips_t}/cpudiff.c ${XSPE_XPS1EMU_DIR}/cpu.c ${XSPE_XPS1EMU_DIR}/gte.c)
            set(args 600 100 1)                 # programs, steps, seed
        endif()
        add_test(NAME mips_${t}diff_cases
            COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DXPS1EMU=${XSPE_XPS1EMU_DIR}
                "-DSRCS=${srcs}" "-DARGS=${args} -DCTIL_OPTS=@${xspe_ctil_optdir}/mips_${t}diff_cases.rsp" -DOUT=${cases} -P ${mips_t}/refcases.cmake)
        set_tests_properties(mips_${t}diff_cases PROPERTIES FIXTURES_SETUP mips_${t}cases)
        xspe_eval_test(mips_${t}diff ${XSPE_CORE} ${XSPE_MIPS} ${cases} ${mips_t}/${t}diff.lisp ${mips_t}/run.lisp)
        xspe_lower_test(mips_${t}diff ${XSPE_CORE} ${XSPE_MIPS} ${cases} ${mips_t}/${t}diff.lisp)
        set_tests_properties(mips_${t}diff lower_mips_${t}diff PROPERTIES FIXTURES_REQUIRED mips_${t}cases)
    endforeach()
endif()

xspe_eval_test(mips_mmi ${XSPE_CORE} ${mips_ps} ${mips_t}/mmi.lisp)
# QFSRV for each byte count, evaluated and lowered: no value past 128 bits on the way
xspe_eval_test(mips_qfsrv ${XSPE_CORE} ${mips_ps} ${mips_t}/qfsrv.lisp ${mips_t}/run.lisp)
xspe_lower_test(mips_qfsrv ${XSPE_CORE} ${mips_ps} ${mips_t}/qfsrv.lisp)
xspe_eval_test(mips_fpu ${XSPE_CORE} ${mips_ps} ${mips_t}/fpu.lisp)
# RSQRT.S's O and U: updated without a build model (the LLE side), left as
# they were in an hle build (eehle.lisp: the hle switch on)
xspe_eval_test(mips_rsqflag ${XSPE_CORE} ${mips_ps} ${mips_t}/rsqflag.lisp)
xspe_eval_test(mips_rsqflag_hle ${XSPE_CORE} ${mips_t}/eehle.lisp ${mips_ps} ${mips_t}/rsqflag.lisp)
# eefloat.lisp (primitives and rules) against the integer implementation it replaced
xspe_eval_test(mips_eefloat ${XSPE_CORE} ${mips_ps} ${mips_t}/eeref.lisp)
xspe_eval_test(mips_vu0 ${XSPE_CORE} ${mips_ps} ${mips_t}/vu0.lisp)
# an R5900 program (MIPS III, MMI, FPU, VU0) evaluated and lowered to C
xspe_eval_test(mips_eeprog ${XSPE_CORE} ${mips_ps} ${mips_t}/eeprog.lisp ${mips_t}/run.lisp)
xspe_lower_test(mips_ee ${XSPE_CORE} ${mips_ps} ${mips_t}/eeprog.lisp)

# The N64's RSP (model rsp): its own build of the description with only
# that model (XSPE_MIPS_RSP), whatever XSPE_MIPS_MODELS holds; the
# encodings, the scalar unit's own instructions, DMEM and IMEM, the vector
# unit on values from [AETHER64]'s formulas, and a program run to BREAK
# (rsp.lisp), evaluated; the program also lowered to C (rspprog.lisp).
set(xspe_lisp_saved ${XSPE_LISP})
set(xspe_mips_models_saved ${XSPE_MIPS_MODELS})
set(XSPE_LISP)
set(XSPE_MIPS_MODELS rsp)
include(${PROJECT_SOURCE_DIR}/src/isa/mips/files.cmake)
set(XSPE_MIPS_RSP ${XSPE_LISP})
set(XSPE_MIPS_MODELS ${xspe_mips_models_saved})
set(XSPE_LISP ${xspe_lisp_saved})
xspe_eval_test(mips_rsp ${XSPE_CORE} ${XSPE_MIPS_RSP} ${mips_t}/rsp.lisp)
xspe_eval_test(mips_rspprog ${XSPE_CORE} ${XSPE_MIPS_RSP} ${mips_t}/rspprog.lisp ${mips_t}/run.lisp)
xspe_lower_test(mips_rspprog ${XSPE_CORE} ${XSPE_MIPS_RSP} ${mips_t}/rspprog.lisp)
# the vector unit's instructions against a plain reading of each, one lane at a time
xspe_eval_test(mips_rspref ${XSPE_CORE} ${XSPE_MIPS_RSP} ${mips_t}/rspref.lisp)

# The vector unit against the C it was translated from: [AETHER64]'s
# src/rsp/rsp_vu.c, which rspdiff.c builds on the host from
# XSPE_AETHER64_DIR into random cases (every instruction of COP2, LWC2 and
# SWC2 on random states); rspdiff.lisp runs them through the description,
# evaluated and lowered. Not added when the directory has no rsp_vu.c.
set(XSPE_AETHER64_DIR $ENV{HOME}/aether64 CACHE PATH
    "an Aether64 checkout (src/rsp/rsp_vu.c), the reference of the test mips_rspdiff")
if(EXISTS ${XSPE_AETHER64_DIR}/src/rsp/rsp_vu.c)
    set(cases ${CMAKE_CURRENT_BINARY_DIR}/mips/rspcases.lisp)
    add_test(NAME mips_rspdiff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DXPS1EMU=${XSPE_AETHER64_DIR}/src/rsp
            "-DCFLAGS=-std=c23;-I${XSPE_AETHER64_DIR}/include" -DSRCS=${mips_t}/rspdiff.c
            "-DARGS=2000;1" -DOUT=${cases} -P ${mips_t}/refcases.cmake)
    set_tests_properties(mips_rspdiff_cases PROPERTIES FIXTURES_SETUP mips_rspcases)
    xspe_eval_test(mips_rspdiff ${XSPE_CORE} ${XSPE_MIPS_RSP} ${cases} ${mips_t}/rspdiff.lisp ${mips_t}/run.lisp)
    xspe_lower_test(mips_rspdiff ${XSPE_CORE} ${XSPE_MIPS_RSP} ${cases} ${mips_t}/rspdiff.lisp)
    set_tests_properties(mips_rspdiff lower_mips_rspdiff PROPERTIES FIXTURES_REQUIRED mips_rspcases)
endif()

# The VR4300 (the N64's CPU), a description of its own (vr4300 alone, the
# flat memory): it is not one of XSPE_MIPS_MODELS by default (a big-endian
# model beside the little-endian ones would make the flat memory's order
# ambiguous outside an instruction). Each test in the LLE build (no build
# model: every switch off) and the ones whose results differ or must not,
# in the HLE build too (vrhle.lisp: the hle switch on).
xspe_mips_files(mips_vr vr4300 OFF)
set(mips_vrhle ${XSPE_CORE} ${mips_t}/vrhle.lisp ${mips_vr})
set(mips_vrlle ${XSPE_CORE} ${mips_vr})
# its call effects (VR4300-TRANSLATE, VR4300-PC-TARGET: DEFCALL) held to their bodies in each build
xspe_eval_test(mips_vrcall ${mips_vrlle} ${mips_t}/vrcall.lisp)
xspe_eval_test(mips_vrcall_hle ${mips_vrhle} ${mips_t}/vrcall.lisp)
xspe_eval_test(mips_vrsem ${mips_vrlle} ${mips_t}/vrsem.lisp)
xspe_eval_test(mips_vrsem_hle ${mips_vrhle} ${mips_t}/vrsem.lisp)
xspe_eval_test(mips_vrcop0 ${mips_vrlle} ${mips_t}/vrcop0.lisp)
xspe_eval_test(mips_vrcop0_hle ${mips_vrhle} ${mips_t}/vrcop0.lisp)
xspe_eval_test(mips_vrfpu ${mips_vrlle} ${mips_t}/vrfpu.lisp)
xspe_eval_test(mips_vrlle ${mips_vrlle} ${mips_t}/vrlle.lisp)
xspe_eval_test(mips_vrfpu_hle ${mips_vrhle} ${mips_t}/vrfpu.lisp)
xspe_eval_test(mips_vrenc ${mips_vrlle} ${mips_t}/vrenc.lisp)
xspe_eval_test(mips_vrgap ${mips_vrlle} ${mips_t}/vrgap.lisp)
xspe_eval_test(mips_vrgaph ${mips_vrhle} ${mips_t}/vrgaph.lisp)
# libultra's patterns (src/sys/n64/libultra.lisp, :via :match): optn64's words, the tree against the naive scan
xspe_eval_test(n64_libultra ${mips_vrlle} ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp
    ${xspe_tests}/sys/n64/libultra.lisp)

# The Allegrex (the PSP's CPU), a description of its own (allegrex alone, the flat memory): its own
# instructions, the R3000A's it shares and its FPU on sample values (alxsem), its VFPU (vfpusem), the encodings against
# LLVM's and the decoder's round trips (enc.lisp over this model), and a program evaluated and lowered.
xspe_mips_files(mips_alx allegrex OFF)
xspe_eval_test(mips_alxsem ${XSPE_CORE} ${mips_alx} ${mips_t}/alxsem.lisp)
xspe_eval_test(mips_vfpusem ${XSPE_CORE} ${mips_alx} ${mips_t}/vfpusem.lisp)
# the functions and the generator against what a PSP printed (pspautotests' outputs, fetched at the pin
# with XSPE_PSPAUTOTESTS=ON, or a folder holding them; each file's SHA-512 is checked)
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
xspe_test_input(XSPE_PSPAUTOTESTS_DIR PATH "a folder with pspautotests' exact.expected and vrnd.expected (XSPE_PSPAUTOTESTS=ON fetches them)"
    mips_vfpufn mips_vfpurnd)
if(XSPE_PSPAUTOTESTS_DIR_GIVEN)
    set(cases ${CMAKE_CURRENT_BINARY_DIR}/mips/pspauto.lisp)
    add_test(NAME mips_pspauto_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DSRC=${mips_t}/pspauto.c -DDIR=${XSPE_PSPAUTOTESTS_DIR}
            -DJSON=${PROJECT_SOURCE_DIR}/cpmfile.json -DOUT=${cases} -P ${mips_t}/pspauto.cmake)
    set_tests_properties(mips_pspauto_cases PROPERTIES FIXTURES_SETUP mips_pspauto)
    xspe_eval_test(mips_vfpufn ${XSPE_CORE} ${mips_alx} ${cases} ${mips_t}/vfpufn.lisp)
    xspe_eval_test(mips_vfpurnd ${XSPE_CORE} ${mips_alx} ${cases} ${mips_t}/vfpurnd.lisp)
    set_tests_properties(mips_vfpufn mips_vfpurnd PROPERTIES FIXTURES_REQUIRED mips_pspauto)
endif()
xspe_eval_test(mips_alxenc ${XSPE_CORE} ${mips_alx} ${mips_t}/enc.lisp)
xspe_eval_test(mips_alxprog ${XSPE_CORE} ${mips_alx} ${mips_t}/alxprog.lisp ${mips_t}/run.lisp)
xspe_lower_test(mips_alx ${XSPE_CORE} ${mips_alx} ${mips_t}/alxprog.lisp)

xspe_mips_files(mips_oct octeon OFF)
xspe_eval_test(mips_octsem ${XSPE_CORE} ${mips_oct} ${mips_t}/octsem.lisp)
xspe_eval_test(mips_octprog ${XSPE_CORE} ${mips_oct} ${mips_t}/octprog.lisp ${mips_t}/run.lisp)
xspe_lower_test(mips_oct ${XSPE_CORE} ${mips_oct} ${mips_t}/octprog.lisp)
