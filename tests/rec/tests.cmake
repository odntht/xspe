# SPDX-License-Identifier: GPL-3.0-or-later
# The PPU recompiler (src/rec): emitters against their isel plans, and
# recompiled runs (the C ctil emits, whose blocks are real x86-64) against
# golden output (under XSPE_ECL_ORACLE also against ECL, which interprets).
# Only for a build whose CPU host has a recompiler (XSPE_REC, docs/isa.md)
# and whose guest is the PPU (the Vita's recompiler build has the AArch32
# guest's glue in XSPE_REC, which these tests do not load).
# The lowered rec tests search their plans in ctil's workers (ctil --workers, docs/ctil.md): half the build's
# (XSPE_CTIL_WORKERS), so that ctest -j with the cores runs two of them at once; their plans and their
# whole runs are kept for the next run (tests/CMakeLists.txt: the search cache and ctil's run cache).
math(EXPR xspe_rec_workers "(${XSPE_CTIL_WORKERS} + 1) / 2")
set(xspe_rec_props PROCESSORS ${xspe_rec_workers})

# Parallel sharded xspe_search_fixture setups: splits a slow search into PARTS fixture CTests
# (<prefix>_0..<prefix>_<PARTS-1>) that share ctil workers and populate XSPE_SEARCH_CACHE in parallel.
function(xspe_rec_sharded_search prefix parts)
    cmake_parse_arguments(PARSE_ARGV 2 sh "" "PAIR" "TESTS;INPUT")
    math(EXPR workers "(${XSPE_CTIL_WORKERS} + ${parts} - 1) / ${parts}")
    math(EXPR last "${parts} - 1")
    foreach(k RANGE ${last})
        set(opts --set search-part=${k})
        if(sh_PAIR)
            list(APPEND opts --set search-pair=${sh_PAIR})
        endif()
        xspe_search_fixture(${prefix}_${k} TESTS ${sh_TESTS} WORKERS ${workers} OPTS ${opts} INPUT ${sh_INPUT})
    endforeach()
endfunction()
set(rec_auto_gen ${CMAKE_CURRENT_BINARY_DIR}/gen/rec)
# The VR4300 recompiled onto IA-32 (src/rec/mips.lisp, n64.lisp, mipsi386m.lisp) against its interpreter, in any build: lowered
# to C with -m32 -march=i486 where the compiler can (XSPE_HAVE_I486, tests/CMakeLists.txt), so the blocks
# are i486 code; the machine's part is tests/rec/vrn64.lisp's, the build it stands in tests/rec/vrbuild.lisp's (first,
# as a build's gen/build.lisp: the MIPS description reads the build as its macros expand)
if(NOT DEFINED XSPE_HAVE_I486)
    message(FATAL_ERROR "XSPE_HAVE_I486 is not defined: its check (tests/CMakeLists.txt, check_c_source_runs) must run before the i486 tests read it")
endif()
if(XSPE_HAVE_I486)
    xspe_mips_files(rec_vr vr4300 ON)
    i386_files(rec_vr_i386 i486 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
    set(rec_vr_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/vrbuild.lisp ${rec_vr} ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp ${rec_vr_i386}
        ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386})
    foreach(f package regmap mipsi386m hosts emit emitx86 vec space gen genx86 block mips n64)
        list(APPEND rec_vr_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    string(REPLACE ";" "\\;" rec_vr_cc "-DCC=${CMAKE_C_COMPILER};-m32;-march=i486")
    add_test(NAME rec_vr4300_i486
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_vr4300_i486.rsp -DPREFIX=${XSPE_PREFIX} ${rec_vr_cc}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_vr_lisp};${CMAKE_CURRENT_LIST_DIR}/vrdiff.lisp" -DNAME=rec_vr4300_i486
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_vr4300_i486.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_vr4300_i486 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_vr4300_i486 OPTS --workers ${xspe_rec_workers})
endif()
# The VR4300 recompiled onto x86-64 (src/rec/mips.lisp, n64.lisp, mipsx86m.lisp) against its interpreter, the same
# programs (vrdiff.lisp), in any build on an x86-64 machine: the blocks are x86-64 code
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    xspe_mips_files(rec_vr vr4300 ON)
    set(rec_vr_x86_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/vrbuild.lisp ${rec_vr} ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_vr_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_vr_x86_lisp "${rec_auto_gen}" mips x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block mips n64)
        list(APPEND rec_vr_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_vr4300_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_vr4300_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_vr_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/vrdiff.lisp" -DNAME=rec_vr4300_x86
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_vr4300_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    # its emitters' search in workers (src/isel/guest-mips.lisp, MIPS-REC-VARIANTS), as a kit's: the same plans
    # as the other MIPS rec tests' one process
    set_tests_properties(rec_vr4300_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_vr4300_x86 OPTS --workers ${xspe_rec_workers})
    # libultra's functions found by their words and taken over (src/sys/n64/libultra.lisp): interpreted, then
    # recompiled (thunk and inline), and an overlay over a site (vrultra.lisp)
    add_test(NAME rec_vr4300_ultra
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_vr4300_ultra.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_vr_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/vrultra.lisp" -DNAME=rec_vr4300_ultra
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_vr4300_ultra.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_vr4300_ultra PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_vr4300_ultra OPTS --workers ${xspe_rec_workers})
# The N64's RSP recompiled onto x86-64 (src/rec/n64x86.lisp, its map n64x86m.lisp, the CPU's glue first: mips.lisp,
# whose macros it takes, and n64.lisp) against its interpreter (rspdiff.lisp): both MIPS models, its code in IMEM
# kept by content (lcode.lisp)
    xspe_mips_files(rec_rsp "vr4300;rsp" ON)
    set(rec_rsp_x86_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/vrbuild.lisp ${rec_rsp} ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp
        ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_rsp_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_rsp_x86_lisp "${rec_auto_gen}" mips x86)
    foreach(f n64x86m hosts emit emitx86 vec space gen genx86 block lcode mips n64 n64x86)
        list(APPEND rec_rsp_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_rsp_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_rsp_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_rsp_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/rspdiff.lisp" -DNAME=rec_rsp_x86
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_rsp_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_rsp_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_rsp_x86 OPTS --workers ${xspe_rec_workers})
# The PS2's VU1 recompiled onto x86-64 (src/rec/ps2x86.lisp, its map ps2x86m.lisp) against its interpreter
# (vudiff.lisp): random micro programs, the state, data memory and the cycles after each, in lockstep too; its
# code in micro memory kept by content (lcode.lisp)
    set(rec_vu1_x86_lisp ${XSPE_CORE} ${XSPE_MIPS} ${XSPE_VU} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${XSPE_ISEL_VUX86} ${PROJECT_SOURCE_DIR}/src/isel/recplans.lisp)
    foreach(f package regmap ps2x86m hosts emit emitx86 vec space gen genx86 block lcode guest ps2x86)
        list(APPEND rec_vu1_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_vu1_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_vu1_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_vu1_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/vudiff.lisp" -DNAME=rec_vu1_x86
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_vu1_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_vu1_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_vu1_x86 OPTS --workers ${xspe_rec_workers})
    # its blocks' bytes, hashed (bytes.lisp): the golden file names each block a change of the host layer touches
    # in the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES, tests/CMakeLists.txt)
    if(XSPE_REC_BYTES)
        xspe_x86_bytes(rec_bytes_lisp ${rec_vu1_x86_lisp})
        add_test(NAME rec_bytes_vu1
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/vudiff.lisp"
                -DNAME=rec_bytes_vu1 "-DONLY=^bytes " -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_bytes_vu1.out ${xspe_golden_args}
                -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
        set_tests_properties(rec_bytes_vu1 PROPERTIES LABELS golden ${xspe_rec_props})
        # the spill's choice and the exact 0-1 placement on every variant of those plans (src/rec/spillsat.lisp)
        set(rec_spillsat_vu1_lisp ${XSPE_CORE} ${XSPE_MIPS} ${XSPE_VU} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
            ${XSPE_ISEL_VUX86} ${PROJECT_SOURCE_DIR}/src/isel/recplans.lisp)
        foreach(f package regmap ps2x86m hosts emit emitx86 vec space gen genx86 spillsat)
            list(APPEND rec_spillsat_vu1_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
        endforeach()
        xspe_x86_bytes(rec_spillsat_vu1_lisp ${rec_spillsat_vu1_lisp})
        xspe_eval_test(rec_spillsat_vu1 ${rec_spillsat_vu1_lisp} ${CMAKE_CURRENT_LIST_DIR}/spillsatvu1.lisp)
    endif()
endif()
# The PS1's R3000A recompiled onto x86-64 (src/rec/mips.lisp, ps1.lisp, mipsx86m.lisp) against its interpreter on
# the PS1 machine itself (its files, src/sys/ps1), in a PS1 build on an x86-64 machine: random programs run by the
# machine's loop with the recompiler off and on end in the same state and at the same time (r3kdiff.lisp; the build
# r3kps1.lisp describes, the recompiler on)
if(XSPE_MACHINE STREQUAL "ps1" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_r3k_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/r3kps1.lisp ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_PSXGPU}
        ${XSPE_RCNT} ${XSPE_DEV_AUDIO_SPU} ${XSPE_PS1} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_r3k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_r3k_lisp "${rec_auto_gen}" mips x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block mips ps1)
        list(APPEND rec_r3k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_r3000a_ps1
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r3000a_ps1.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_r3k_lisp};${CMAKE_CURRENT_LIST_DIR}/r3kdiff.lisp" -DNAME=rec_r3000a_ps1
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_r3000a_ps1.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_r3000a_ps1 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r3000a_ps1 OPTS --workers ${xspe_rec_workers})
    add_test(NAME rec_r3000a_load_delay
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r3000a_load_delay.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_r3k_lisp};${CMAKE_CURRENT_LIST_DIR}/r3kloaddelay.lisp" -DNAME=rec_r3000a_load_delay
            ${xspe_lowcmp_cache} -P ${CMAKE_CURRENT_LIST_DIR}/selfcheck.cmake)
    set_tests_properties(rec_r3000a_load_delay PROPERTIES PASS_REGULAR_EXPRESSION "PASS" ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r3000a_load_delay OPTS --workers ${xspe_rec_workers})
    # in the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES, tests/CMakeLists.txt)
    if(XSPE_REC_BYTES)
        xspe_x86_bytes(rec_bytes_lisp ${rec_r3k_lisp})
        add_test(NAME rec_bytes_r3000a
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/r3kdiff.lisp"
                -DNAME=rec_bytes_r3000a "-DONLY=^bytes " -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_bytes_r3000a.out ${xspe_golden_args}
                -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
        set_tests_properties(rec_bytes_r3000a PROPERTIES LABELS golden ${xspe_rec_props})
    endif()
endif()
# The PS1's R3000A recompiled onto IA-32 (src/rec/mips.lisp, ps1.lisp, mipsi386m.lisp: a 32-bit model's register in
# a host register) against its interpreter, the same programs (r3kdiff.lisp), in a PS1 build: lowered to C with -m32
# for a Pentium M (the i686 model with MMX and SSE, featsse.lisp, priced by pentm.lisp), the build the Windows 98
# kit makes; no direct stack (the IA-32 map has no :stack-host register), its exits back to the run loop
if(XSPE_MACHINE STREQUAL "ps1" AND XSPE_HAVE_I486)
    i386_files(rec_r3k_i386 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/featsse.lisp)
    set(rec_r3k_i386_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/r3kps1.lisp ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_PSXGPU}
        ${XSPE_RCNT} ${XSPE_DEV_AUDIO_SPU} ${XSPE_PS1} ${rec_r3k_i386}
        ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/pentm.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_MIPSI386})
    foreach(f package regmap mipsi386m hosts emit emitx86 vec space gen genx86 block mips ps1)
        list(APPEND rec_r3k_i386_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    string(REPLACE ";" "\\;" rec_r3k_cc "-DCC=${CMAKE_C_COMPILER};-m32;-march=pentium-m")
    add_test(NAME rec_r3000a_i386
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r3000a_i386.rsp -DPREFIX=${XSPE_PREFIX} ${rec_r3k_cc}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_r3k_i386_lisp};${CMAKE_CURRENT_LIST_DIR}/r3kdiff.lisp" -DNAME=rec_r3000a_i386
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_r3000a_i386.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_r3000a_i386 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r3000a_i386 OPTS --workers ${xspe_rec_workers})
    add_test(NAME rec_r3000a_load_delay_i386
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r3000a_load_delay_i386.rsp -DPREFIX=${XSPE_PREFIX} ${rec_r3k_cc}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_r3k_i386_lisp};${CMAKE_CURRENT_LIST_DIR}/r3kloaddelay.lisp" -DNAME=rec_r3000a_load_delay_i386
            ${xspe_lowcmp_cache} -P ${CMAKE_CURRENT_LIST_DIR}/selfcheck.cmake)
    set_tests_properties(rec_r3000a_load_delay_i386 PROPERTIES PASS_REGULAR_EXPRESSION "PASS" ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r3000a_load_delay_i386 OPTS --workers ${xspe_rec_workers})
endif()
# The Mega Drive's 68000 recompiled onto x86-64 (src/rec/m68kx86m.lisp, m68kx86.lisp, md.lisp) against its
# interpreter on the Mega Drive machine itself (src/sys/md), in an MD build on an x86-64 host: random programs
# and Work RAM self-modifying code run with *REC-ENABLED* 0 and 1 must end in the exact same state and cycle
if(XSPE_MACHINE STREQUAL "md" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_m68k_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/m68kmd.lisp ${XSPE_LIB} ${XSPE_M68K} ${XSPE_Z80}
        ${XSPE_MD} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_M68KX86})
    foreach(f package regmap)
        list(APPEND rec_m68k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_m68k_lisp "${rec_auto_gen}" m68k x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block guest)
        list(APPEND rec_m68k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_guest(rec_m68k_lisp "${rec_auto_gen}" m68k x86)
    list(APPEND rec_m68k_lisp ${PROJECT_SOURCE_DIR}/src/rec/md.lisp)
    add_test(NAME rec_m68000_md
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_m68000_md.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DACCEPT=${XSPE_ACCEPT}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_m68k_lisp};${CMAKE_CURRENT_LIST_DIR}/m68kdiff.lisp" -DNAME=rec_m68000_md
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_m68000_md.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_m68000_md PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_m68000_md OPTS --workers ${xspe_rec_workers})
endif()
# The PSP's Allegrex recompiled onto x86-64 (src/rec/mips.lisp, psp.lisp, mipsx86m.lisp) against its interpreter on
# the PSP machine itself (src/sys/psp), in a PSP build on an x86-64 machine: random programs run by the machine's
# CPU-STEPS with the recompiler off and on end in the same state (alxdiff.lisp; the build alxpsp.lisp describes)
if(XSPE_MACHINE STREQUAL "psp" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_alx_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/alxpsp.lisp ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_PSP}
        ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_alx_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_alx_lisp "${rec_auto_gen}" mips x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block mips psp)
        list(APPEND rec_alx_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_allegrex_psp
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_allegrex_psp.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_alx_lisp};${CMAKE_CURRENT_LIST_DIR}/alxdiff.lisp" -DNAME=rec_allegrex_psp
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_allegrex_psp.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_allegrex_psp PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_allegrex_psp OPTS --workers ${xspe_rec_workers})
endif()
# The PS2's R5900 recompiled onto x86-64 (src/rec/mips.lisp, ps2.lisp, mipsx86m.lisp) against its interpreter on
# the PS2 machine itself (src/sys/ps2), in a PS2 build on an x86-64 machine: random programs run by the machine's
# CPU-STEPS with the recompiler off and on end in the same state (eediff.lisp; the build eeps2.lisp describes)
if(XSPE_MACHINE STREQUAL "ps2" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_ee_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/eeps2.lisp ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_GS} ${XSPE_VU}
        ${XSPE_RCNT} ${XSPE_DEV_AUDIO_SPU} ${XSPE_SPU2} ${XSPE_DEV} ${XSPE_OHCI} ${XSPE_PS2}
        ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_ee_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_ee_lisp "${rec_auto_gen}" mips x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block mips ps2)
        list(APPEND rec_ee_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_r5900_ps2
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r5900_ps2.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_ee_lisp};${CMAKE_CURRENT_LIST_DIR}/eediff.lisp" -DNAME=rec_r5900_ps2
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_r5900_ps2.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_r5900_ps2 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r5900_ps2 OPTS --workers ${xspe_rec_workers})
    # in the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES, tests/CMakeLists.txt)
    if(XSPE_REC_BYTES)
        xspe_x86_bytes(rec_bytes_lisp ${rec_ee_lisp})
        add_test(NAME rec_bytes_r5900
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/eediff.lisp"
                -DNAME=rec_bytes_r5900 "-DONLY=^bytes " -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_bytes_r5900.out ${xspe_golden_args}
                -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
        set_tests_properties(rec_bytes_r5900 PROPERTIES LABELS golden ${xspe_rec_props})
    endif()
endif()
# MIPS RAM windows (loads only): bus readers generated from define-guest-address-map's window table, guarded fast
# path over 8/16/32/64/128 loads, and prefix-exit fallback re-running through mips-bus-read8..128
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    xspe_mips_files(rec_ee_ramwin r5900 ON)
    set(rec_ee_ramwin_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/eeps2.lisp ${rec_ee_ramwin} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_ee_ramwin_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_ee_ramwin_lisp "${rec_auto_gen}" mips x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block mips)
        list(APPEND rec_ee_ramwin_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_lower_run(rec_mips_ram_windows rec_mips_ram_windows NO_ECL ONLY "^PASS" ${rec_ee_ramwin_lisp}
        ${CMAKE_CURRENT_LIST_DIR}/mipsramwin.lisp)
    set_tests_properties(rec_mips_ram_windows PROPERTIES ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_mips_ram_windows OPTS --workers ${xspe_rec_workers})
endif()

# a field of a state register committed from a temporary another commit reads again works on a copy of it (the
# emitter alone, on AArch32's map: MOVS's N and C with a rotated immediate are one value)
if("a32" IN_LIST XSPE_GUESTS AND XSPE_HOST STREQUAL "x86")
    set(rec_fieldpin_lisp ${XSPE_CORE} ${XSPE_A32} ${XSPE_X86} ${XSPE_ISEL_CORE})
    foreach(f package regmap a32x86m hosts emit emitx86 vec space)
        list(APPEND rec_fieldpin_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_eval_test(rec_fieldpin ${rec_fieldpin_lisp} ${CMAKE_CURRENT_LIST_DIR}/fieldpin.lisp)
endif()
# Where the SPU's blocks end on IA-32 (src/rec/spui386.lisp, the PS3 on MS-DOS), in any build: a stop
# and a halt end theirs, as on x86-64
i386_files(rec_spu_i386 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
set(rec_spu_i386_lisp ${XSPE_CORE} ${XSPE_SPU} ${rec_spu_i386} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p6.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386} ${XSPE_ISEL_SPUI386})
foreach(f package regmap spui386m hosts emit emitx86 vec space gen genx86 block lcode guest spui386)
    list(APPEND rec_spu_i386_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_eval_test(rec_spui386_ends ${rec_spu_i386_lisp} ${CMAKE_CURRENT_LIST_DIR}/spui386ends.lisp)
# Lowered IA-32 SPU declared-space call sequence (src/rec/space.lisp, rec-space-store-check)
xspe_lower_run(rec_spui386_space rec_spui386_space NO_ECL ${rec_spu_i386_lisp}
    ${CMAKE_CURRENT_LIST_DIR}/spui386space.lisp)
# A64 recompiled onto x86-64 (src/rec/a64x86.lisp, a64x86m.lisp) against its interpreter (a64diff.lisp), in any
# build on an x86-64 machine: the blocks are x86-64 code reading the wide space; Horizon's part is
# tests/rec/a64hz.lisp's
# In the pinned x86-64-v4 selection (XSPE_X86_V4, tests/CMakeLists.txt), so that its golden lines do not follow the
# building CPU
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$" AND XSPE_REC_V4)
    set(rec_a64_x86_search_lisp ${XSPE_CORE} ${XSPE_A64_EL0} ${CMAKE_CURRENT_LIST_DIR}/a64hz.lisp ${XSPE_X86_V4}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_A64X86} ${CMAKE_CURRENT_LIST_DIR}/a64plans.lisp)
    set(rec_a64_x86_lisp ${rec_a64_x86_search_lisp})
    foreach(f package regmap)
        list(APPEND rec_a64_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_a64_x86_lisp "${rec_auto_gen}" a64 x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block lcode guest place a64x86)
        list(APPEND rec_a64_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_a64_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_a64_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_a64_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/a64diff.lisp" -DNAME=rec_a64_x86
            "-DONLY=^(return|other|eight|calls|prog) "
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_a64_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    # its plans' search (those of the instructions it draws: a64plans.lisp) in 8 parallel search-cache shards
    set_tests_properties(rec_a64_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    set_property(GLOBAL PROPERTY xspe_input_rec_a64_x86 "${rec_a64_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/a64diff.lisp")
    xspe_ctil_opts(TESTS rec_a64_x86 OPTS --workers ${xspe_rec_workers})
    # the guarded call (src/rec/guest.lisp) on the same pair: the A64 fold (src/rec/devirt.lisp, a64devirtfold.lisp)
    # in the translator's first pass, calls through a slot with the vtable the fold proved (the direct exit) and
    # with another (the plain one), each against the interpreter (a64devirt.lisp). Its files are rec_a64_x86's,
    # the fold's before the A64 glue, whose DEFINE-REC-GUEST reads it
    set(rec_a64_devirt_lisp ${rec_a64_x86_lisp})
    list(FIND rec_a64_devirt_lisp ${PROJECT_SOURCE_DIR}/src/rec/a64x86.lisp at)
    if(at LESS 0)
        message(FATAL_ERROR "rec_a64_devirt: rec_a64_x86's files have no src/rec/a64x86.lisp to put the fold before")
    endif()
    list(INSERT rec_a64_devirt_lisp ${at} ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp ${CMAKE_CURRENT_LIST_DIR}/a64devirtfold.lisp)
    add_test(NAME rec_a64_devirt
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_a64_devirt.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_a64_devirt_lisp};${CMAKE_CURRENT_LIST_DIR}/a64devirt.lisp" -DNAME=rec_a64_devirt
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_a64_devirt.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_a64_devirt PROPERTIES LABELS golden ${xspe_rec_props})
    set_property(GLOBAL PROPERTY xspe_input_rec_a64_devirt "${rec_a64_devirt_lisp};${CMAKE_CURRENT_LIST_DIR}/a64devirt.lisp")
    xspe_ctil_opts(TESTS rec_a64_devirt OPTS --workers ${xspe_rec_workers})
    xspe_rec_sharded_search(rec_a64_x86_search 8 TESTS rec_a64_x86 rec_a64_devirt INPUT ${rec_a64_x86_search_lisp})
endif()

# the ahead-of-time output's object writer (src/rec/elfout.lisp), linked with a C driver by the build's C
# compiler, on an x86-64 machine with the unix resolute
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$" AND XSPE_PLATFORM STREQUAL "unix")
    add_test(NAME rec_elfout
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_elfout.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/elfout
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/lib/package.lisp;${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp;${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp;${CMAKE_CURRENT_LIST_DIR}/elfout.lisp"
            -DDRIVER=${CMAKE_CURRENT_LIST_DIR}/elfdrv.c -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_elfout.out ${xspe_golden_args}
            -P ${CMAKE_CURRENT_LIST_DIR}/elfout.cmake)
    set_tests_properties(rec_elfout PROPERTIES LABELS golden)
    # past a room: said in one line, with what was needed, and no object (elffull.lisp)
    add_test(NAME rec_elffull
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_elffull.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/elffull
            "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/lib/package.lisp;${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp;${PROJECT_SOURCE_DIR}/src/run/package.lisp;${PROJECT_SOURCE_DIR}/src/run/hosts.lisp;${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp;${CMAKE_CURRENT_LIST_DIR}/elffull.lisp"
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_elffull.out ${xspe_golden_args} -P ${CMAKE_CURRENT_LIST_DIR}/elffull.cmake)
    set_tests_properties(rec_elffull PROPERTIES LABELS golden TIMEOUT 300)
endif()

# aotopt's value numbering (src/rec/aot.lisp, #1300) read from the C bitcode's description: each instruction a value,
# a store or neither, its sources and its operation; segments through the pass, the floating values and sext64 a
# list of opcode numbers missed, addi 0, a load after a store, a dead write, a division and an atomic load
xspe_eval_test(rec_aotvn ${XSPE_CORE} ${XSPE_CBC} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp ${PROJECT_SOURCE_DIR}/src/run/package.lisp
    ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp ${CMAKE_CURRENT_LIST_DIR}/aotvn.lisp)
# a function's liveness (src/rec/aot.lisp, E3) read from the same description: where each instruction goes on, what
# it reads and writes; aotopt dropping a copy no path of its function reads, keeping one outside a function and
# before a call; a compare dead past the branch that reads it
xspe_eval_test(rec_aotlive ${XSPE_CORE} ${XSPE_CBC} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp ${PROJECT_SOURCE_DIR}/src/run/package.lisp
    ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp ${CMAKE_CURRENT_LIST_DIR}/aotlive.lisp)

# The C bitcode recompiled onto x86-64 (src/rec/cbcx86.lisp, cbcx86m.lisp) against its interpreter (cbcdiff.lisp),
# in any build on an x86-64 machine: 256 registers, the first 64 held in host registers and the rest in the state
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_cbc_x86_lisp ${XSPE_CORE} ${XSPE_CBC} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_CBCX86})
    foreach(f package regmap)
        list(APPEND rec_cbc_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_cbc_x86_lisp "${rec_auto_gen}" cbc x86)
    foreach(f hosts emit emitx86 vec space gen genx86 block lcode guest place)
        list(APPEND rec_cbc_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_guest(rec_cbc_x86_lisp "${rec_auto_gen}" cbc x86)
    add_test(NAME rec_cbc_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_cbc_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_cbc_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/cbcdiff.lisp" -DNAME=rec_cbc_x86
            "-DONLY=^prog "
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_cbc_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    # its plans' search (cbc-x86-tilings) in the rec tests' workers (above)
    set_tests_properties(rec_cbc_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_cbc_x86 OPTS --workers ${xspe_rec_workers})
endif()

# devirtualisation (src/rec/devirt.lisp): the fold made from the A64 description over a block of virtual calls, the
# RTTI reader of the aapcs64 object model over a hand-built Itanium image: direct, guarded and unknown calls
xspe_eval_test(rec_devirt ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp ${CMAKE_CURRENT_LIST_DIR}/devirtimg.lisp ${CMAKE_CURRENT_LIST_DIR}/devirt.lisp)
# the same fold made from the A32 description on the Vita's model, a9, whatever the build's XSPE_A32_MODELS, the
# aapcs32 model (a function pointer's bit 0 selecting T32): each instruction's condition, BX and BLX interworking,
# the target's instruction set from the slot's word, the fold's refusals
xspe_isa_with_models(rec_devirt_a32_isa a32 ${PROJECT_SOURCE_DIR}/src/isa/a32 a9 ${XSPE_A32})
xspe_eval_test(rec_devirt_a32 ${XSPE_CORE} ${rec_devirt_a32_isa} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/devirtimg.lisp ${CMAKE_CURRENT_LIST_DIR}/devirta32.lisp)
# the same fold made from the PPU description, the ppc64-elf model (the PS3: 4-byte pointers, a slot an OPD's
# address): the vptr, the slot, the OPD's entry, the call through CTR or LR; conditional calls, the fold's refusals
xspe_eval_test(rec_devirt_ppc ${XSPE_CORE} ${XSPE_PPC} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp ${CMAKE_CURRENT_LIST_DIR}/devirtimg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/devirtppc.lisp)
# the units and slots of the hosts' register files and views, their encodings' reach, and the vector lists the
# recompiler derives from them (x86-64 with AVX-512, A64, SPU), against the manuals' values; the weighted
# preferences of a derived map
xspe_eval_test(rec_slots ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_EL0} ${XSPE_SPU} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/regmap.lisp
    ${CMAKE_CURRENT_LIST_DIR}/slots.lisp)

if(NOT "ppc" IN_LIST XSPE_GUESTS)
    return()
endif()
set(rec_t ${CMAKE_CURRENT_LIST_DIR})
set(rec_core ${PROJECT_SOURCE_DIR}/src/rec)
# the recompiler's files for the PS3's pairs on an x86-64 host, which the pinned tests read on any host: what
# src/rec/files.cmake loads for them, so that a file it adds is read here too
block(PROPAGATE rec_x86)
    set(XSPE_LISP)
    set(XSPE_HOST x86)
    set(XSPE_MACHINE ps3)
    set(XSPE_MACHINE_INTERP OFF)
    xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${rec_core} x86 cell ppc spu)
    include(${rec_core}/files.cmake)
    set(rec_x86 ${XSPE_LISP})
endblock()
set(rec_lisp_pinned ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_SPUSPV} ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${isel_ppu_plans} ${rec_x86})
xspe_eval_test(rec_enc ${rec_lisp_pinned} ${rec_t}/enc.lisp)
# the A64 emitter's composite forms word by word (the halfword store with REV16, the 7-bit shifts, NEON/FP glue & pool), on any host
xspe_eval_test(rec_a64emit ${XSPE_CORE} ${XSPE_PPC} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_A64} ${XSPE_ISEL_PPCA64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_core}/ppca64m.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emita64.lisp ${rec_core}/veca64.lisp ${rec_core}/spacea64.lisp
    ${rec_core}/gen.lisp ${rec_core}/gena64.lisp ${rec_t}/a64emit.lisp)
set_tests_properties(rec_a64emit PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_a64emit OPTS --workers ${XSPE_CTIL_WORKERS})
# PS3 (PPU + SPU) on A64: full recompiler stack (src/rec/files.cmake with XSPE_HOST=a64),
# verifying emitter coverage/decode and bit-exact differential execution through isa.a64
block(PROPAGATE rec_a64)
    set(XSPE_LISP)
    set(XSPE_HOST a64)
    set(XSPE_MACHINE ps3)
    set(XSPE_MACHINE_INTERP OFF)
    xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${rec_core} a64 cell ppc spu)
    include(${rec_core}/files.cmake)
    set(rec_a64 ${XSPE_LISP})
endblock()
set(rec_a64_search_lisp ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE}
    ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_A64} ${XSPE_ISEL_PPCA64} ${XSPE_ISEL_SPUA64}
    ${rec_t}/spua64plans.lisp)
set(rec_a64_lisp ${rec_a64_search_lisp} ${rec_a64})
xspe_lower_run(rec_spua64 rec_spua64 NO_ECL
    PARTS "emit,spu-core,spu-ext,ppu"
    ${rec_a64_lisp} ${rec_t}/spua64.lisp)
set_tests_properties(rec_spua64 PROPERTIES TIMEOUT 3600 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_spua64 OPTS --workers ${XSPE_CTIL_WORKERS})
xspe_rec_sharded_search(rec_spua64_ppu_search 8 PAIR ppca64 TESTS rec_spua64 INPUT ${rec_a64_search_lisp})
xspe_rec_sharded_search(rec_spua64_spu_search 8 PAIR spua64 TESTS rec_spua64 INPUT ${rec_a64_search_lisp})
# each SPU instruction's price on the CPU host and on the GPU, and programs
# priced whole at a job chain's parallelism (place.lisp), in the
# pinned selection: the prices are the same on any building CPU
# rec_place places code on the GPU, which needs a GPU model with a warp. The generic GPU model has none: it keeps only
# the parameters every measured card has, and the M5 gives no warp (src/isa/spirv/cost/generic.lisp). So this test
# takes a measured card's model in its place, the GT 1030's (gp108, warp 32)
list(TRANSFORM rec_lisp_pinned REPLACE "/spirv/cost/generic\\.lisp$" "/spirv/cost/nvidia/pascal/gp108.lisp"
    OUTPUT_VARIABLE rec_lisp_place)
xspe_eval_test(rec_place ${rec_lisp_place} ${rec_t}/place.lisp)
# the SPU plan search these two share (src/rec/spux86.lisp's define-rec-guest, in the pinned selection)
xspe_search_fixture(rec_search_pinned TESTS rec_enc INPUT ${rec_lisp_pinned})
# rec_place reads the GT 1030's GPU model in the generic one's place (above): its search is its own
xspe_search_fixture(rec_search_place TESTS rec_place INPUT ${rec_lisp_place})
# the refusals below, on every host: the pinned selection in the build's mode (gen/build.lisp), whose warnings come
# before them as they come before the kit's
set(rec_lisp_pinned_mode ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_SPUSPV} ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86}
    ${isel_ppu_plans} ${rec_x86})
# a second guest's map that differs in a shared role: refused, both said
xspe_eval_test(rec_regmapmix ${rec_lisp_pinned_mode} ${rec_t}/regmapmix.lisp)
# the vector scratch, all sixteen XMM registers, shared by the build's guests
xspe_eval_test(rec_regmapvec ${rec_lisp_pinned_mode} ${rec_t}/regmapvec.lisp)
# the register maps derived from the hosts' descriptions (regmap.lisp, REGMAP-DERIVE): each CPU host's, RV64's from
# its ABI alone; every x86-64 pair's against the table it wrote by hand; a pin without a reason refused
xspe_eval_test(rec_regmapderive ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_t}/regmapderive.lisp)
# fewer instances in the table than the machine runs: refused, both counts said
xspe_eval_test(rec_lcodemach ${rec_lisp_pinned_mode} ${rec_t}/lcodemach.lisp)
# the SPU plan search these three share
xspe_search_fixture(rec_search_pinned_mode TESTS rec_regmapmix rec_regmapvec rec_lcodemach
    INPUT ${rec_lisp_pinned_mode})
set(rec_spu ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp ${rec_t}/spuglue.lisp)
xspe_eval_test(rec_spuenc ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${rec_spu} ${rec_t}/spuenc.lisp)
# its SPU plan search (spuglue.lisp's, in the pinned selection)
xspe_search_fixture(rec_spuenc_search TESTS rec_spuenc INPUT ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${rec_spu})
# SPU channel call lowering (rdch, wrch, rchcnt) through spux86.lisp: decode, block formation,
# stall/resume, outbound mbox, MFC DMA, halt, and lockstep checks against the interpreter
set(rec_spu_full ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp)
xspe_rec_auto_regmap(rec_spu_full "${rec_auto_gen}" spu x86)
list(APPEND rec_spu_full
    ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/block.lisp ${rec_core}/lcode.lisp
    ${rec_core}/guest.lisp ${rec_core}/place.lisp ${rec_core}/spux86.lisp)
xspe_eval_test(rec_spuchan ${rec_spu_full} ${rec_t}/spuchan.lisp)
# its SPU plan search (src/rec/spux86.lisp's define-rec-guest)
xspe_search_fixture(rec_spuchan_search TESTS rec_spuchan INPUT ${rec_spu_full})
# each host's 128-bit moves name forms the x86 description has (vec.lisp)
xspe_eval_test(rec_vmoves ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_t}/vmoves.lisp)
# an instruction holding every scratch register asks for one more: the run stops, saying so
xspe_eval_test(rec_scratchfull ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/scratchfull.lisp)
xspe_eval_test(rec_scratchfullg ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/scratchfullg.lisp)
# a full constant pool stops the run with its counts
xspe_eval_test(rec_poolfull ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/poolfull.lisp)
xspe_eval_test(rec_poolreads ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/poolreads.lisp)
# a covered instruction the map cannot hold says so, with the numbers
xspe_eval_test(rec_unfit ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/unfitm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/unfit.lisp)
# a variant past the scratch registers and the pool through the state's spill area
xspe_eval_test(rec_spill ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/spill.lisp)
# how the emitter computes a variant's plans: the subplans it computes once, the order of the operands and the
# writes, no read of guest memory made twice
set(rec_plans_lisp ${XSPE_CORE} ${XSPE_PPC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp)
xspe_rec_auto_regmap(rec_plans_lisp "${rec_auto_gen}" ppc x86)
list(APPEND rec_plans_lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/plans.lisp)
xspe_eval_test(rec_plans ${rec_plans_lisp})
# which operands of a form may be read from the pool
xspe_eval_test(rec_poolops ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/poolops.lisp)
# ... and its script's failure: a program that says DIFFER
add_test(NAME rec_bench_differ
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_bench_differ.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/benchdiffer
        "-DINPUT=${XSPE_CORE};${rec_t}/benchdiffer.lisp" -P ${rec_t}/bench.cmake)
set_tests_properties(rec_bench_differ PROPERTIES PASS_REGULAR_EXPRESSION "the benchmark failed \\(0\\)")

# the tests below run the recompiled code (x86-64 JIT execution on an x86-64 host only):
# the build's own x86 selection (its cost model, the building CPU's features;
# tests/CMakeLists.txt), and so the kit's plans, searched once per build
# (cmake/kit.cmake), when the build makes them
if(XSPE_REC AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(amd64|AMD64|x86_64)$")
    set(rec_plans)
    set(rec_build)
    if(kit_plans_ppcx86)
        set(rec_plans ${kit_plans_ppcx86})
        # the kit's plans are searched in the build's selection (its mode: an hle build leaves FPSCR's flags
        # out of the float instructions, which its plans then compute alone): the interpreter they run against reads it too
        set(rec_build ${XSPE_BUILD_LISP})
    endif()
    # what the kit loads before the recompiler: the plans it makes ahead, then src/isel/recplans.lisp, which keeps
    # them and searches the SPU's
    set(rec_isel ${XSPE_CORE} ${rec_build} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_SPUSPV} ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${rec_plans} ${XSPE_ISEL_RECPLANS})
    set(rec_lisp_build ${rec_isel} ${XSPE_REC})
    # the plans recplans.lisp keeps, which the recompiler's call takes as they are, with no second search
    if(XSPE_ISEL_RECPLANS)
        xspe_eval_test(rec_recplans ${rec_isel} ${rec_t}/recplans.lisp)
    endif()
    xspe_lower_run(rec_diff rec_diff ${rec_lisp_build} ${rec_t}/diff.lisp)
    # the bytes of rec_diff's blocks and of rec_spuvec's, hashed (bytes.lisp): the golden files name each block a
    # change of the host layer touches. In the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES,
    # tests/CMakeLists.txt), so not with the kit's plans (searched in the build's) nor its mode: their own search,
    # each with its fixture
    if(XSPE_REC_BYTES)
        set(rec_bytes_isel ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86_BYTES} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_SPUSPV} ${XSPE_ISEL_X86} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${XSPE_ISEL_RECPLANS})
        xspe_lower_run(rec_bytes_ppu rec_bytes_ppu NO_ECL ONLY "^bytes " ${rec_bytes_isel} ${XSPE_REC} ${rec_t}/bytes.lisp
            ${rec_t}/diff.lisp)
        if(XSPE_ISEL_RECPLANS)
            xspe_search_fixture(rec_bytes_ppu_search TESTS rec_bytes_ppu INPUT ${rec_bytes_isel})
        else()
            xspe_search_fixture(rec_bytes_ppu_search TESTS rec_bytes_ppu INPUT ${rec_bytes_isel} ${XSPE_REC})
        endif()
        xspe_lower_run(rec_bytes_spu rec_bytes_spu NO_ECL ONLY "^bytes " ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_BYTES} ${rec_spu}
            ${rec_t}/bytes.lisp ${rec_t}/spuvec.lisp)
        # the spill's choice (gen.lisp, SPILL-SELECT) and the exact 0-1 placement on satcore (src/rec/spillsat.lisp,
        # src/isel/placesat.lisp) on every variant of the rec_bytes tests' plans and of rec_spill's: no difference.
        # Their searches are the rec_bytes tests' (the same files first)
        xspe_eval_test(rec_spillsat ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_BYTES} ${rec_spu} ${rec_core}/spillsat.lisp
            ${rec_t}/spillsat.lisp)
        xspe_search_fixture(rec_bytes_spu_search TESTS rec_bytes_spu rec_spillsat INPUT ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_BYTES} ${rec_spu})
        set(rec_spillsat_ppu_lisp ${rec_bytes_isel} ${rec_core}/package.lisp ${rec_core}/regmap.lisp)
        xspe_rec_auto_regmap(rec_spillsat_ppu_lisp "${rec_auto_gen}" ppc x86)
        list(APPEND rec_spillsat_ppu_lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp
            ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/spillsat.lisp ${rec_t}/spillsatppu.lisp)
        xspe_eval_test(rec_spillsat_ppu ${rec_spillsat_ppu_lisp})
        xspe_search_fixture(rec_spillsat_ppu_search TESTS rec_spillsat_ppu INPUT ${rec_bytes_isel})
    endif()
    # PPU code-cache invalidation (os-code-gone: PRX unload/reload at a reclaimed address, chained blocks,
    # and lwarx/stwcx./mfocrf/bctrl lock-free queue parity against the interpreter)
    xspe_lower_run(rec_ppccodegone rec_ppccodegone ${rec_isel} ${rec_t}/ppclv2.lisp ${XSPE_REC} ${rec_t}/ppccodegone.lisp)
    # four host threads run one program's blocks at once, translating them as they meet them
    xspe_lower_run(rec_threads rec_threads ${rec_lisp_build} ${rec_t}/threads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # 128-bit operands and a declared space in recompiled code: every SPU instruction isel covers on the
    # x86-64 table, emitted from its plan and run against the interpreter (the recompiler's core with the
    # test's own SPU glue: the build's PowerPC pair is not in it). In the pinned x86-64-v4 selection (XSPE_X86_V4,
    # tests/CMakeLists.txt), so that its golden lines do not follow the building CPU
    if(XSPE_REC_V4)
        xspe_lower_run(rec_spuvec rec_spuvec ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_V4} ${rec_spu} ${rec_t}/spuvec.lisp)
        # its SPU plan search (spuglue.lisp's, in that selection) in 4 parallel search-cache shards
        xspe_rec_sharded_search(rec_spuvec_search 4 TESTS rec_spuvec INPUT ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_V4} ${rec_spu})
    endif()
    # the same on the single-precision instructions alone, in an hle build (no FPSCR flags): fm, fa and fs
    # and fma on random states and on every pair of edge lanes, with squares and a result over an operand
    set(rec_spuf_search ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp ${XSPE_SPU} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_t}/spufloat.lisp)
    xspe_lower_run(rec_spuvecf rec_spuvecf ${rec_spuf_search}
        ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp
        ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
        ${rec_t}/spuglue.lisp ${rec_t}/spuvec.lisp)
    # its search (spufloat.lisp, PAIR-SEARCH)
    xspe_search_fixture(rec_spuvecf_search TESTS rec_spuvecf INPUT ${rec_spuf_search})
    # the singles again with no build model (the FPSCR's flags kept, as an lle build keeps them): their plans hold
    # more XMM than the map's scratch and read the pool more often than an instruction's share, so they run
    # through the state's spill area (src/rec/vec.lisp)
    set(rec_spufl_search ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_t}/spufloat.lisp)
    xspe_lower_run(rec_spuvecfl rec_spuvecfl ${rec_spufl_search}
        ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp
        ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
        ${rec_t}/spuglue.lisp ${rec_t}/spuvec.lisp)
    xspe_search_fixture(rec_spuvecfl_search TESTS rec_spuvecfl INPUT ${rec_spufl_search})
    # the same on the double-precision instructions alone, in an hle build: each on every pair of edge doublewords,
    # to nearest natively and, the arithmetic, with the FPSCR's modes toward zero (the seed's test, the interpreter); the
    # model with the optional compares and dftsv (pxc8i), so that theirs are proved too
    set(rec_spud_search ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp ${XSPE_SPU_PXC8I} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_t}/spudouble.lisp)
    xspe_lower_run(rec_spuvecd rec_spuvecd ${rec_spud_search}
        ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp
        ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
        ${rec_t}/spuglue.lisp ${rec_t}/spuvec.lisp)
    xspe_search_fixture(rec_spuvecd_search TESTS rec_spuvecd INPUT ${rec_spud_search})
    # the doubles again with no build model (the FPSCR's flags kept, as an lle build keeps them): the same edge
    # doublewords, the FPSCR compared with the registers; the flags' plans read the two directed results, EVEX forms
    # with embedded rounding (AVX-512F), so it takes the pinned x86-64-v4 selection (XSPE_X86_V4,
    # tests/CMakeLists.txt) and a building CPU without it does not register it
    if(XSPE_REC_V4)
        set(rec_spudl_search ${XSPE_CORE} ${XSPE_SPU_PXC8I} ${XSPE_X86_V4}
            ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_t}/spudouble.lisp)
        xspe_lower_run(rec_spuvecdl rec_spuvecdl ${rec_spudl_search}
            ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp
            ${rec_core}/emit.lisp ${rec_core}/emitx86.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
            ${rec_t}/spuglue.lisp ${rec_t}/spuvec.lisp)
        xspe_search_fixture(rec_spuvecdl_search TESTS rec_spuvecdl INPUT ${rec_spudl_search})
    endif()

    # the real disc (tests/sys/ps3/loader/tests.cmake's XSPE_TEST_DISC), compiled,
    # interpreted and recompiled: both runs must end alike. A game run
    # (gamerun_rec_disc), not a test, so the suite runs anywhere
    include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
    xspe_test_input(XSPE_TEST_DISC FILEPATH "a PS3 disc image the game runs gamerun_kit_disc and gamerun_rec_disc boot" gamerun_rec_disc)
    if(XSPE_TEST_DISC_GIVEN)
    add_custom_target(gamerun_rec_disc
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/disc
            "-DDISC=${XSPE_TEST_DISC}"
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_SPIRV};${XSPE_X86_BUILD};${XSPE_RSX};${XSPE_LV2};${XSPE_LOADER};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_SPUSPV};${XSPE_ISEL_X86};${XSPE_ISEL_PPCX86};${XSPE_ISEL_SPUX86};${rec_plans};${XSPE_REC};${rec_t}/disc.lisp"
            -P ${rec_t}/disc.cmake
        DEPENDS ctil USES_TERMINAL VERBATIM)
    endif()

    # the speed of recompiled code against the interpreter's: a target, not a test (`ninja rec_bench`), as nothing
    # compares its times and its check, the end state recompiled against interpreted, is rec_diff's on more
    # programs. It prints its times and fails when a loop ends in another state ("DIFFER"); it reads the build's
    # search cache as the rec tests do
    add_custom_target(rec_bench
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctilw_rsp} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bench
            "-DINPUT=${rec_lisp_build};${rec_t}/bench.lisp" -P ${rec_t}/bench.cmake
        DEPENDS ctil USES_TERMINAL VERBATIM)

    # the same for the SPU's single-precision multiply-adds (spubench.lisp): `ninja rec_spubench`
    add_custom_target(rec_spubench
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctilw_rsp} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/spubench
            "-DINPUT=${rec_lisp_build};${rec_t}/spubench.lisp" -P ${rec_t}/bench.cmake
        DEPENDS ctil USES_TERMINAL VERBATIM)

    # blocks of code in a guest's own memory (lcode.lisp), found by content, on
    # SPU local stores: jobs loaded over each other, writes told and not told
    xspe_lower_run(rec_lcode rec_lcode ${rec_lisp_build} ${rec_t}/lcode.lisp)
    # the same table found, filled and written by four host threads at once
    xspe_lower_run(rec_lcode_threads rec_lcode_threads ${rec_lisp_build} ${rec_t}/lcodethreads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # the SPU recompiled (spux86.lisp) against interpreted: every slot of the
    # state after each program, and each block in lockstep
    xspe_lower_run(rec_spudiff rec_spudiff ${rec_lisp_build} ${rec_t}/spudiff.lisp)
    # SPU block links survive writes to other pages and break on writes to either page of their target
    xspe_lower_run(rec_spupagelinks rec_spupagelinks ${rec_lisp_build} ${rec_t}/spupagelinks.lisp)
    # four SPUs' blocks run, translated and found by content on four host threads at once
    xspe_lower_run(rec_sputhreads rec_sputhreads ${rec_lisp_build} ${rec_t}/sputhreads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)

    # the SPU plan search these tests share (src/isel/recplans.lisp's, or src/rec/spux86.lisp's define-rec-guest
    # in a build without it; docs/isel.md, "The search cache")
    set(rec_search_tests rec_diff rec_ppccodegone rec_threads rec_lcode rec_lcode_threads rec_spudiff rec_spupagelinks rec_sputhreads)
    if(XSPE_ISEL_RECPLANS)
        xspe_search_fixture(rec_search TESTS rec_recplans ${rec_search_tests} INPUT ${rec_isel})
    else()
        xspe_search_fixture(rec_search TESTS ${rec_search_tests} INPUT ${rec_lisp_build})
    endif()
else()
    message(STATUS "rec x86-64 execution tests not registered: host processor is ${CMAKE_SYSTEM_PROCESSOR}, XSPE_HOST=${XSPE_HOST}")
endif()
