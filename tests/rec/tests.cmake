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
# isel_vux86's plans (tests/isel/tests.cmake: its files, isel_vu_search_lisp), the VU upper auto pair's search in
# parts (vuplans.lisp), in the pinned selection the isel tests print plans in
if(TEST isel_vux86)
    xspe_rec_sharded_search(isel_vux86_search 16 PAIR vux86 TESTS isel_vux86 INPUT ${isel_vu_search_lisp})
endif()
# isel_r5900x86's and isel_verify_join's plans, the R5900 auto pair's search in parts (eeplans.lisp)
if(TEST isel_r5900x86)
    xspe_rec_sharded_search(isel_r5900x86_search 8 PAIR mipsx86 TESTS isel_r5900x86 isel_verify_join
        INPUT ${isel_r5900_search_lisp})
endif()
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
    foreach(f package regmap)
        list(APPEND rec_vr_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_vr_lisp "${rec_auto_gen}" mips i386)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block mips n64)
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
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block mips n64)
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
# The N64's RSP recompiled onto x86-64 (src/rec/n64.lisp, its map n64x86m.lisp, the CPU's glue first: mips.lisp,
# whose macros it takes) against its interpreter (rspdiff.lisp): both MIPS models, its code in IMEM
# kept by content (lcode.lisp)
    xspe_mips_files(rec_rsp "vr4300;rsp" ON)
    set(rec_rsp_x86_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/vrbuild.lisp ${rec_rsp} ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp
        ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86})
    foreach(f package regmap)
        list(APPEND rec_rsp_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_rsp_x86_lisp "${rec_auto_gen}" mips x86)
    xspe_rec_machine_auto_regmap(rec_rsp_x86_lisp "${rec_auto_gen}" n64 x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode mips n64)
        list(APPEND rec_rsp_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_rsp_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_rsp_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_rsp_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/rspdiff.lisp" -DNAME=rec_rsp_x86
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_rsp_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_rsp_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_rsp_x86 OPTS --workers ${xspe_rec_workers})
endif()
# The N64 (VR4300 + RSP) on A64: full recompiler stack (src/rec/files.cmake with XSPE_HOST=a64, zero-file
# mipsa64 auto-pair and auto-regmaps), verifying A64 decode and bit-exact execution through isa.a64
xspe_mips_files(rec_n64_a64_mips "vr4300;rsp" ON)
block(PROPAGATE rec_n64_a64_rec)
    set(XSPE_LISP)
    set(XSPE_HOST a64)
    set(XSPE_MACHINE n64)
    set(XSPE_MACHINE_INTERP OFF)
    xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${PROJECT_SOURCE_DIR}/src/rec a64 vr4300 mips)
    include(${PROJECT_SOURCE_DIR}/src/rec/files.cmake)
    set(rec_n64_a64_rec ${XSPE_LISP})
endblock()
set(rec_n64_a64_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/vrbuild.lisp ${rec_n64_a64_mips}
    ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp
    ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64} ${XSPE_ISEL_MIPSA64} ${rec_n64_a64_rec})
xspe_lower_run(rec_n64_a64 rec_n64_a64 NO_ECL
    ${rec_n64_a64_lisp} ${CMAKE_CURRENT_LIST_DIR}/n64a64.lisp)
set_tests_properties(rec_n64_a64 PROPERTIES TIMEOUT 1800 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_n64_a64 OPTS --workers ${XSPE_CTIL_WORKERS})
# PS1 R3000A on PPC64: full recompiler stack (src/rec/files.cmake with XSPE_HOST=ppc, XSPE_MACHINE=ps1,
# zero-file mipsppc auto-pair + auto-regmap), verifying PPC64 decode and bit-exact execution through isa.ppc
xspe_mips_files(rec_r3k_ppc_mips "r3000a" ON)
xspe_ppc_files(rec_r3k_ppc_isa cell OFF)
block(PROPAGATE rec_r3k_ppc_rec)
    set(XSPE_LISP)
    set(XSPE_HOST ppc)
    set(XSPE_MACHINE ps1)
    set(XSPE_MACHINE_INTERP OFF)
    xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${PROJECT_SOURCE_DIR}/src/rec ppc r3000a mips)
    include(${PROJECT_SOURCE_DIR}/src/rec/files.cmake)
    set(rec_r3k_ppc_rec ${XSPE_LISP})
endblock()
set(rec_r3k_ppc_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/r3kps1.lisp ${rec_r3k_ppc_mips}
    ${CMAKE_CURRENT_LIST_DIR}/r3kps1stub.lisp ${rec_r3k_ppc_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${XSPE_ISEL_MIPSPPC} ${rec_r3k_ppc_rec})
xspe_lower_run(rec_r3000a_ppc rec_r3000a_ppc NO_ECL
    ${rec_r3k_ppc_lisp} ${CMAKE_CURRENT_LIST_DIR}/r3kppc.lisp)
set_tests_properties(rec_r3000a_ppc PROPERTIES TIMEOUT 1800 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_r3000a_ppc OPTS --workers ${XSPE_CTIL_WORKERS})
# N64 (VR4300 + RSP) on PPC64: full recompiler stack (src/rec/files.cmake with XSPE_HOST=ppc, XSPE_MACHINE=n64,
# zero-file mipsppc auto-pair and auto-regmaps), verifying PPC64 decode and bit-exact execution through isa.ppc
xspe_mips_files(rec_n64_ppc_mips "vr4300;rsp" ON)
block(PROPAGATE rec_n64_ppc_rec)
    set(XSPE_LISP)
    set(XSPE_HOST ppc)
    set(XSPE_MACHINE n64)
    set(XSPE_MACHINE_INTERP OFF)
    xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${PROJECT_SOURCE_DIR}/src/rec ppc vr4300 mips)
    include(${PROJECT_SOURCE_DIR}/src/rec/files.cmake)
    set(rec_n64_ppc_rec ${XSPE_LISP})
endblock()
set(rec_n64_ppc_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/vrbuild.lisp ${rec_n64_ppc_mips}
    ${CMAKE_CURRENT_LIST_DIR}/vrn64.lisp ${PROJECT_SOURCE_DIR}/src/sys/n64/libultra.lisp
    ${rec_r3k_ppc_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC} ${XSPE_ISEL_MIPSPPC} ${rec_n64_ppc_rec})
xspe_lower_run(rec_n64_ppc rec_n64_ppc NO_ECL
    ${rec_n64_ppc_lisp} ${CMAKE_CURRENT_LIST_DIR}/n64ppc.lisp)
set_tests_properties(rec_n64_ppc PROPERTIES TIMEOUT 1800 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_n64_ppc OPTS --workers ${XSPE_CTIL_WORKERS})
# PS2 R5900 on PPC64: full recompiler stack (src/rec/files.cmake with XSPE_HOST=ppc, XSPE_MACHINE=ps2,
# zero-file mipsppc auto-pair + auto-regmap), verifying PPC64 decode and bit-exact execution through isa.ppc
xspe_mips_files(rec_r59_ppc_mips "r5900" ON)
block(PROPAGATE rec_r59_ppc_rec)
    set(XSPE_LISP)
    set(XSPE_HOST ppc)
    set(XSPE_MACHINE ps2)
    set(XSPE_MACHINE_INTERP OFF)
    xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${PROJECT_SOURCE_DIR}/src/rec ppc r5900 mips)
    include(${PROJECT_SOURCE_DIR}/src/rec/files.cmake)
    set(rec_r59_ppc_rec ${XSPE_LISP})
endblock()
set(rec_r59_ppc_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/eeps2.lisp ${rec_r59_ppc_mips}
    ${CMAKE_CURRENT_LIST_DIR}/r5900ps2stub.lisp ${rec_r3k_ppc_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${XSPE_ISEL_MIPSPPC} ${rec_r59_ppc_rec})
xspe_lower_run(rec_r5900_ppc rec_r5900_ppc NO_ECL
    ${rec_r59_ppc_lisp} ${CMAKE_CURRENT_LIST_DIR}/needs.lisp ${CMAKE_CURRENT_LIST_DIR}/r5900ppc.lisp)
set_tests_properties(rec_r5900_ppc PROPERTIES TIMEOUT 1800 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_r5900_ppc OPTS --workers ${XSPE_CTIL_WORKERS})
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
# A block that waits in the middle of an access while others run on its host thread (waitcode.lisp): the record of its
# chain after it, and the run's end when the code region was emptied meanwhile
xspe_lower_run(rec_waitcode rec_waitcode NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/waitcode.lisp)
xspe_lower_run(rec_waitcode_drop rec_waitcode NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/waitcode.lisp ARGS drop)
set_tests_properties(rec_waitcode_drop PROPERTIES PASS_REGULAR_EXPRESSION
    "trap:[ \n]+the[ \n]+recompiled[ \n]+code[ \n]+was[ \n]+dropped[ \n]+while[ \n]+its[ \n]+block[ \n]+waited")
# The PS2's VU1 recompiled onto x86-64 (src/rec/vu.lisp, derived regmap) against its interpreter
# (vudiff.lisp): random micro programs, the state, data memory and the cycles after each, in lockstep too; its
# code in micro memory kept by content (lcode.lisp). The VU upper auto pair's plans are searched in parts ahead,
# each part a fixture (vuplans.lisp): one process searching, sampling and proving them all ran out of conses
    set(rec_vu1_search_lisp ${XSPE_CORE} ${XSPE_MIPS} ${XSPE_VU} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${XSPE_ISEL_VUX86} ${CMAKE_CURRENT_LIST_DIR}/vuplans.lisp)
    # the EE's MIPS glue beside VU1, as in the PS2's kit (the PS2's build, eeps2.lisp, whose CPU mips.lisp runs;
    # its isel pair; idiom.lisp and mips.lisp below): a guest file that took a shared function of emit.lisp for
    # its own layout once wrote VU1's VI into VF
    set(rec_vu1_x86_lisp ${rec_vu1_search_lisp} ${CMAKE_CURRENT_LIST_DIR}/eeps2.lisp ${XSPE_ISEL_MIPSX86}
        ${PROJECT_SOURCE_DIR}/src/isel/recplans.lisp)
    foreach(f package regmap)
        list(APPEND rec_vu1_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_vu1_x86_lisp "${rec_auto_gen}" mips x86)
    xspe_rec_machine_auto_regmap(rec_vu1_x86_lisp "${rec_auto_gen}" ps2 x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest idiom mips vu)
        list(APPEND rec_vu1_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_vu1_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_vu1_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_vu1_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/vudiff.lisp" -DNAME=rec_vu1_x86
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_vu1_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_vu1_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_vu1_x86 OPTS --workers ${xspe_rec_workers})
    set_property(GLOBAL PROPERTY xspe_input_rec_vu1_x86 "${rec_vu1_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/vudiff.lisp")
    xspe_rec_sharded_search(rec_vu1_x86_search 16 PAIR vux86 TESTS rec_vu1_x86 INPUT ${rec_vu1_search_lisp})
    # its blocks' bytes, hashed (bytes.lisp): the golden file names each block a change of the host layer touches
    # in the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES, tests/CMakeLists.txt)
    if(XSPE_REC_BYTES)
        xspe_x86_bytes(rec_bytes_lisp ${rec_vu1_x86_lisp})
        add_test(NAME rec_bytes_vu1
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_bytes_vu1.rsp ${xspe_test_caches} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/vudiff.lisp"
                -DNAME=rec_bytes_vu1 "-DONLY=^bytes " -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_bytes_vu1.out ${xspe_golden_args}
                -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
        set_tests_properties(rec_bytes_vu1 PROPERTIES LABELS golden ${xspe_rec_props})
        xspe_ctil_opts(TESTS rec_bytes_vu1 OPTS --workers ${xspe_rec_workers})
        set_property(GLOBAL PROPERTY xspe_input_rec_bytes_vu1
            "${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/vudiff.lisp")
        # the spill's choice and the exact 0-1 placement on every variant of those plans (src/rec/spillsat.lisp)
        set(rec_spillsat_vu1_lisp ${rec_vu1_search_lisp} ${PROJECT_SOURCE_DIR}/src/isel/recplans.lisp)
        foreach(f package regmap)
            list(APPEND rec_spillsat_vu1_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
        endforeach()
        xspe_rec_machine_auto_regmap(rec_spillsat_vu1_lisp "${rec_auto_gen}" ps2 x86)
        foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 spillsat)
            list(APPEND rec_spillsat_vu1_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
        endforeach()
        xspe_x86_bytes(rec_spillsat_vu1_lisp ${rec_spillsat_vu1_lisp})
        xspe_eval_test(rec_spillsat_vu1 ${rec_spillsat_vu1_lisp} ${CMAKE_CURRENT_LIST_DIR}/spillsatvu1.lisp)
        set_tests_properties(rec_spillsat_vu1 PROPERTIES ${xspe_rec_props})
        xspe_ctil_opts(TESTS rec_spillsat_vu1 OPTS --workers ${xspe_rec_workers})
        # the plans of both, in the rec_bytes tests' pinned selection
        xspe_x86_bytes(rec_bytes_vu1_search_lisp ${rec_vu1_search_lisp})
        xspe_rec_sharded_search(rec_bytes_vu1_search 16 PAIR vux86 TESTS rec_bytes_vu1 rec_spillsat_vu1
            INPUT ${rec_bytes_vu1_search_lisp})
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
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block mips ps1)
        list(APPEND rec_r3k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_r3000a_ps1
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r3000a_ps1.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_r3k_lisp};${CMAKE_CURRENT_LIST_DIR}/r3kdiff.lisp" -DNAME=rec_r3000a_ps1
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_r3000a_ps1.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_r3000a_ps1 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r3000a_ps1 OPTS --workers ${xspe_rec_workers})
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
    foreach(f package regmap)
        list(APPEND rec_r3k_i386_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_r3k_i386_lisp "${rec_auto_gen}" mips i386)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block mips ps1)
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
endif()
# The Z80 recompiled onto x86-64 (zero-file z80x86 auto-pair, src/rec/z80.lisp) against its interpreter:
# all 131 single-byte 4 T-state opcodes, mixed native/fallback blocks, prefix-exit cuts, and cache invalidation
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_z80_x86_lisp ${XSPE_CORE} ${XSPE_Z80} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_Z80X86})
    foreach(f package regmap)
        list(APPEND rec_z80_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_z80_x86_lisp "${rec_auto_gen}" z80 x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block guest z80)
        list(APPEND rec_z80_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_z80_x86
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_z80_x86.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_z80_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/z80diff.lisp" -DNAME=rec_z80_x86
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_z80_x86.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_z80_x86 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_z80_x86 OPTS --workers ${xspe_rec_workers})
endif()
# The MD machine's 68000 recompiled onto x86-64 (src/rec/m68k.lisp, md.lisp) against its
# interpreter on the machine itself (src/sys/md), in an MD build on an x86-64 host: random programs
# and Work RAM self-modifying code run with *REC-ENABLED* 0 and 1 must end in the exact same state and cycle
if(XSPE_MACHINE STREQUAL "md" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_m68k_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/m68kmd.lisp ${XSPE_LIB} ${XSPE_M68K} ${XSPE_Z80}
        ${XSPE_SN76489} ${XSPE_MD} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_M68KX86})
    foreach(f package regmap)
        list(APPEND rec_m68k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_m68k_lisp "${rec_auto_gen}" m68k x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block guest m68k md)
        list(APPEND rec_m68k_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_m68000_md
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_m68000_md.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DACCEPT=${XSPE_ACCEPT}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_m68k_lisp};${CMAKE_CURRENT_LIST_DIR}/m68kdiff.lisp" -DNAME=rec_m68000_md
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_m68000_md.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_m68000_md PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_m68000_md OPTS --workers ${xspe_rec_workers})
endif()
# The arcade boards' 68000 recompiled onto x86-64 (src/rec/m68k.lisp, <board>.lisp) against the
# interpreter on each board itself: random mixed programs, Work RAM self-modifying code, and banked
# ROM switching (on Neo Geo) run with *REC-ENABLED* 0 and 1 must end in the exact same state and cycle
if(XSPE_MACHINE MATCHES "^(cave|cps1|neogeo|segas16|taitof2|toaplan1)$"
        AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    string(TOUPPER "${XSPE_MACHINE}" _rec_arc_upper)
    set(rec_arc_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M68K})
    if(XSPE_MACHINE MATCHES "^(cps1|neogeo|segas16|taitof2|toaplan1)$")
        list(APPEND rec_arc_lisp ${XSPE_Z80})
    endif()
    foreach(_dev ${XSPE_MACHINE_BASE})
        if(_dev MATCHES "([^/]+)$")
            string(TOUPPER "${CMAKE_MATCH_1}" _dev_upper)
            list(APPEND rec_arc_lisp ${XSPE_${_dev_upper}})
        endif()
    endforeach()
    list(APPEND rec_arc_lisp ${XSPE_${_rec_arc_upper}} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_M68KX86})
    foreach(f package regmap)
        list(APPEND rec_arc_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_arc_lisp "${rec_auto_gen}" m68k x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block guest m68k ${XSPE_MACHINE})
        list(APPEND rec_arc_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_lower_test(rec_m68000_${XSPE_MACHINE} ${rec_arc_lisp} ${CMAKE_CURRENT_LIST_DIR}/m68karcade.lisp)
    set_tests_properties(lower_rec_m68000_${XSPE_MACHINE} PROPERTIES ${xspe_rec_props})
    xspe_ctil_opts(TESTS lower_rec_m68000_${XSPE_MACHINE} OPTS --workers ${xspe_rec_workers})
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
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block mips psp)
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
    # the R5900 auto pair's plans searched in parts ahead by the fixtures below (eeplans.lisp)
    set(rec_ee_search_lisp ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/eeps2.lisp ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_GS} ${XSPE_VU}
        ${XSPE_RCNT} ${XSPE_DEV_AUDIO_SPU} ${XSPE_SPU2} ${XSPE_DEV} ${XSPE_OHCI} ${XSPE_PS2}
        ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${CMAKE_CURRENT_LIST_DIR}/eeplans.lisp)
    set(rec_ee_lisp ${rec_ee_search_lisp})
    foreach(f package regmap)
        list(APPEND rec_ee_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_ee_lisp "${rec_auto_gen}" mips x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block mips ps2)
        list(APPEND rec_ee_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_r5900_ps2
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_r5900_ps2.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_ee_lisp};${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/eediff.lisp" -DNAME=rec_r5900_ps2
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_r5900_ps2.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_r5900_ps2 PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_r5900_ps2 OPTS --workers ${xspe_rec_workers})
    set_property(GLOBAL PROPERTY xspe_input_rec_r5900_ps2 "${rec_ee_lisp};${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/eediff.lisp")
    xspe_rec_sharded_search(rec_r5900_ps2_search 8 PAIR mipsx86 TESTS rec_r5900_ps2 INPUT ${rec_ee_search_lisp})
    # in the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES, tests/CMakeLists.txt)
    if(XSPE_REC_BYTES)
        xspe_x86_bytes(rec_bytes_lisp ${rec_ee_lisp})
        add_test(NAME rec_bytes_r5900
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/eediff.lisp"
                -DNAME=rec_bytes_r5900 "-DONLY=^bytes " -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_bytes_r5900.out ${xspe_golden_args}
                -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
        set_tests_properties(rec_bytes_r5900 PROPERTIES LABELS golden ${xspe_rec_props})
        set_property(GLOBAL PROPERTY xspe_input_rec_bytes_r5900
            "${rec_bytes_lisp};${CMAKE_CURRENT_LIST_DIR}/bytes.lisp;${CMAKE_CURRENT_LIST_DIR}/needs.lisp;${CMAKE_CURRENT_LIST_DIR}/eediff.lisp")
        xspe_x86_bytes(rec_bytes_ee_search_lisp ${rec_ee_search_lisp})
        xspe_rec_sharded_search(rec_bytes_r5900_search 8 PAIR mipsx86 TESTS rec_bytes_r5900 INPUT ${rec_bytes_ee_search_lisp})
    endif()
endif()

# a field of a state register committed from a temporary another commit reads again works on a copy of it (the
# emitter alone, on AArch32's map: MOVS's N and C with a rotated immediate are one value)
if("a32" IN_LIST XSPE_GUESTS AND XSPE_HOST STREQUAL "x86")
    set(rec_fieldpin_lisp ${XSPE_CORE} ${XSPE_A32} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86})
    foreach(f package regmap)
        list(APPEND rec_fieldpin_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_fieldpin_lisp "${rec_auto_gen}" a32 x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space)
        list(APPEND rec_fieldpin_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_eval_test(rec_fieldpin ${rec_fieldpin_lisp} ${CMAKE_CURRENT_LIST_DIR}/fieldpin.lisp)
endif()
# AArch32 blocks that end in a conditional branch, taken and not, against the interpreter (a32cond.lisp): the
# condition is outside the branch's plan, so what the plan says of its target holds only where it is taken
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    xspe_isa_with_models(rec_a32_cond_isa a32 ${PROJECT_SOURCE_DIR}/src/isa/arm/a32 a9 ${XSPE_A32_FLAT})
    set(rec_a32_cond_lisp ${XSPE_CORE} ${rec_a32_cond_isa} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${XSPE_ISEL_A32X86} ${CMAKE_CURRENT_LIST_DIR}/a32plans.lisp ${PROJECT_SOURCE_DIR}/src/isel/liveness.lisp)
    foreach(f package regmap)
        list(APPEND rec_a32_cond_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_a32_cond_lisp "${rec_auto_gen}" a32 x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest place a32)
        list(APPEND rec_a32_cond_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    add_test(NAME rec_a32_cond
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_a32_cond.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_a32_cond_lisp};${CMAKE_CURRENT_LIST_DIR}/a32cond.lisp" -DNAME=rec_a32_cond
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_a32_cond.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_a32_cond PROPERTIES LABELS golden)
    set_property(GLOBAL PROPERTY xspe_input_rec_a32_cond "${rec_a32_cond_lisp};${CMAKE_CURRENT_LIST_DIR}/a32cond.lisp")
endif()
# Where the SPU's blocks end on IA-32 (src/rec/spu.lisp, the PS3 on MS-DOS), in any build: a stop
# and a halt end theirs, as on x86-64
i386_files(rec_spu_i386 i686 ${PROJECT_SOURCE_DIR}/tests/isa/x86/ia32/feat0.lisp)
set(rec_spu_i386_lisp ${XSPE_CORE} ${XSPE_SPU} ${rec_spu_i386} ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/p6.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost.lisp ${XSPE_ISEL_CORE} ${XSPE_ISEL_I386}
    ${XSPE_ISEL_SPUI386})
foreach(f package regmap)
    list(APPEND rec_spu_i386_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_regmap(rec_spu_i386_lisp "${rec_auto_gen}" spu i386)
foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest spu)
    list(APPEND rec_spu_i386_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_eval_test(rec_spui386_ends ${rec_spu_i386_lisp} ${CMAKE_CURRENT_LIST_DIR}/spui386ends.lisp)
# Lowered IA-32 SPU declared-space call sequence (src/rec/space.lisp, rec-space-store-check)
xspe_lower_run(rec_spui386_space rec_spui386_space NO_ECL ${rec_spu_i386_lisp}
    ${CMAKE_CURRENT_LIST_DIR}/spui386space.lisp)
# A64 recompiled onto x86-64 (src/rec/a64.lisp, derived regmap) against its interpreter (a64diff.lisp), in any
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
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest place a64)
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
    list(FIND rec_a64_devirt_lisp ${PROJECT_SOURCE_DIR}/src/rec/a64.lisp at)
    if(at LESS 0)
        message(FATAL_ERROR "rec_a64_devirt: rec_a64_x86's files have no src/rec/a64.lisp to put the fold before")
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
    # indirect branches (RET to four call sites, BR through a jump table) whose cells name other blocks go on
    # through block.lisp's table (the table probe, src/rec/hosts.lisp) against the interpreter, whole and in small
    # budgets; then code written over and gone, which the next run's RET must reach (indbr.lisp)
    add_test(NAME rec_indbr
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_indbr.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_a64_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/indbr.lisp" -DNAME=rec_indbr
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_indbr.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_indbr PROPERTIES LABELS golden ${xspe_rec_props})
    set_property(GLOBAL PROPERTY xspe_input_rec_indbr "${rec_a64_x86_lisp};${CMAKE_CURRENT_LIST_DIR}/indbr.lisp")
    xspe_ctil_opts(TESTS rec_indbr OPTS --workers ${xspe_rec_workers})
    xspe_rec_sharded_search(rec_a64_x86_search 8 TESTS rec_a64_x86 rec_a64_devirt rec_indbr INPUT ${rec_a64_x86_search_lisp})
    # what DMB, DSB and ISB order between two threads on two host threads: outcomes that may never come, counted (no
    # ECL: each thread waits for the other). rec_a64_x86's files in a build whose guest threads run at once, with the
    # plans of its own few instructions
    string(REPLACE "${CMAKE_CURRENT_LIST_DIR}/a64plans.lisp" "${CMAKE_CURRENT_LIST_DIR}/a64orderplans.lisp"
        rec_a64_order_lisp "${rec_a64_x86_lisp}")
    list(LENGTH XSPE_CORE at)
    list(INSERT rec_a64_order_lisp ${at} ${PROJECT_SOURCE_DIR}/tests/core/orderbuild.lisp)
    xspe_lower_run(rec_a64_order rec_a64_order NO_ECL ${rec_a64_order_lisp} ${CMAKE_CURRENT_LIST_DIR}/a64order.lisp
        ${CMAKE_CURRENT_LIST_DIR}/threads.h ${CMAKE_CURRENT_LIST_DIR}/threads.c)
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

# PE/COFF (coffout.lisp) and Mach-O 64 (machout.lisp) relocatable object writers over elfout's tables (x86-64 and A64)
xspe_eval_test(rec_objout ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp ${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/coffout.lisp ${PROJECT_SOURCE_DIR}/src/rec/machout.lisp
    ${CMAKE_CURRENT_LIST_DIR}/objout.lisp)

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
# its registers numbered again by live range (tools/cbcaot/recolour.lisp), over that liveness: small functions, each
# word before and after, then random ones run both ways, each read finding the value it did
xspe_eval_test(rec_aotrecolour ${XSPE_CORE} ${XSPE_CBC} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp ${PROJECT_SOURCE_DIR}/src/run/package.lisp
    ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp
    ${PROJECT_SOURCE_DIR}/tools/cbcaot/recolour.lisp ${CMAKE_CURRENT_LIST_DIR}/aotrecolour.lisp)
# a tree of compares as a jump by a table (tools/cbcaot/switch.lisp): small switches, then random ones run both ways
xspe_eval_test(rec_aotswitch ${XSPE_CORE} ${XSPE_CBC} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp ${PROJECT_SOURCE_DIR}/src/run/package.lisp
    ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/elfout.lisp ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp
    ${PROJECT_SOURCE_DIR}/tools/cbcaot/switch.lisp ${CMAKE_CURRENT_LIST_DIR}/aotswitch.lisp)

# The C bitcode recompiled onto x86-64 (src/rec/cbcx86.lisp, cbcx86m.lisp) against its interpreter (cbcdiff.lisp),
# in any build on an x86-64 machine: 256 registers, the first 64 held in host registers and the rest in the state
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    set(rec_cbc_x86_lisp ${XSPE_CORE} ${XSPE_CBC} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_CBCX86})
    foreach(f package regmap)
        list(APPEND rec_cbc_x86_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_cbc_x86_lisp "${rec_auto_gen}" cbc x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest place)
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
    # declarative DEFINSN JIT loop-idiom synthesis (src/rec/idiom.lisp) on CBC -> x86-64:
    # runs synthesized vector loops against the interpreter across lengths, alignments, overlaps,
    # out-of-RAM fallback, and mid-loop budget exhaustion
    set(rec_cbc_idiom_lisp ${XSPE_CORE} ${XSPE_CBC} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_CBCX86})
    foreach(f package regmap)
        list(APPEND rec_cbc_idiom_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_cbc_idiom_lisp "${rec_auto_gen}" cbc x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest idiom emitx86idiom emitidiom place)
        list(APPEND rec_cbc_idiom_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    list(APPEND rec_cbc_idiom_lisp ${CMAKE_CURRENT_LIST_DIR}/cbcidfold.lisp)
    xspe_rec_auto_guest(rec_cbc_idiom_lisp "${rec_auto_gen}" cbc x86)
    add_test(NAME rec_cbc_idiom
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/rec_cbc_idiom.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${rec_cbc_idiom_lisp};${CMAKE_CURRENT_LIST_DIR}/cbcid.lisp" -DNAME=rec_cbc_idiom
            -DEXPECTED=${XSPE_GOLDEN_DIR}/rec_cbc_idiom.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${PROJECT_SOURCE_DIR}/tests/lowcmp.cmake)
    set_tests_properties(rec_cbc_idiom PROPERTIES LABELS golden ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_cbc_idiom OPTS --workers ${xspe_rec_workers})
    # what the recompiler may emit on a build CPU without AVX-512 (hostv3.lisp in the place of the build's CPU)
    set(rec_hostfeat_lisp ${XSPE_CORE} ${XSPE_CBC} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86})
    list(TRANSFORM rec_hostfeat_lisp REPLACE "^.*/hostcpu\\.lisp$" "${CMAKE_CURRENT_LIST_DIR}/hostv3.lisp"
        REGEX "^${XSPE_GEN_DIR}/")
    foreach(f package regmap)
        list(APPEND rec_hostfeat_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_rec_auto_regmap(rec_hostfeat_lisp "${rec_auto_gen}" cbc x86)
    foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space idiom emitx86idiom)
        list(APPEND rec_hostfeat_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
    endforeach()
    xspe_eval_test(rec_hostfeat ${rec_hostfeat_lisp} ${CMAKE_CURRENT_LIST_DIR}/hostfeat.lisp)
endif()

# devirtualisation (src/rec/devirt.lisp): the fold made from the A64 description over a block of virtual calls, the
# RTTI reader of the aapcs64 object model over a hand-built Itanium image: direct, guarded and unknown calls
xspe_eval_test(rec_devirt ${XSPE_CORE} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp ${CMAKE_CURRENT_LIST_DIR}/devirtimg.lisp ${CMAKE_CURRENT_LIST_DIR}/devirt.lisp)
# the same fold made from the A32 description on the Vita's model, a9, whatever the build's XSPE_A32_MODELS, the
# aapcs32 model (a function pointer's bit 0 selecting T32): each instruction's condition, BX and BLX interworking,
# the target's instruction set from the slot's word, the fold's refusals. The fold reads a load as a read of memory,
# so the description comes without a machine's bus (the GBA's and the DS's builds have one), here and below
xspe_isa_with_models(rec_devirt_a32_isa a32 ${PROJECT_SOURCE_DIR}/src/isa/arm/a32 a9 ${XSPE_A32_FLAT})
xspe_eval_test(rec_devirt_a32 ${XSPE_CORE} ${rec_devirt_a32_isa} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/devirtimg.lisp ${CMAKE_CURRENT_LIST_DIR}/devirta32.lisp)
# the same fold made from the PPU description, the ppc64-elf model (the PS3: 4-byte pointers, a slot an OPD's
# address): the vptr, the slot, the OPD's entry, the call through CTR or LR; conditional calls, the fold's refusals
xspe_ppc_files(rec_devirt_ppc_isa cell OFF)
xspe_eval_test(rec_devirt_ppc ${XSPE_CORE} ${rec_devirt_ppc_isa} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/devirt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/devirtimg.lisp ${CMAKE_CURRENT_LIST_DIR}/devirtppc.lisp)
# declarative DEFINSN loop-idiom recognition (src/rec/idiom.lisp) across 5 guest ISAs (A64, PPU, A32, CBC, RV64):
# proves zero hardcoded guest opcodes and formal soundness rejection on all 5 ISAs
xspe_rv64_files(rec_idiom_rv64_isa rv64g)
xspe_eval_test(rec_idiom_multi ${XSPE_CORE} ${XSPE_A64_EL0} ${rec_devirt_ppc_isa} ${rec_devirt_a32_isa} ${XSPE_CBC}
    ${rec_idiom_rv64_isa} ${XSPE_ISEL_CORE} ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/idiom.lisp ${CMAKE_CURRENT_LIST_DIR}/idiom_multi.lisp)
# an access with an order of its own is no part of an idiom where the guest's threads run at once
xspe_eval_test(rec_idiom_order ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/core/orderbuild.lisp ${XSPE_A64_EL0} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/idiom.lisp ${CMAKE_CURRENT_LIST_DIR}/idiomorder.lisp)
# the units and slots of the hosts' register files and views, their encodings' reach, and the vector lists the
# recompiler derives from them (x86-64 with AVX-512, A64, SPU), against the manuals' values; the weighted
# preferences of a derived map
xspe_eval_test(rec_slots ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_EL0} ${XSPE_SPU} ${XSPE_ISEL_CORE}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/regmap.lisp
    ${CMAKE_CURRENT_LIST_DIR}/slots.lisp)

# a program of the SPU written by src/rec/emitspu.lisp, every instruction chosen by its DEFINSN, run in isa.spu's own
# executor (spuloop.lisp: the loop, for the tests that run it)
xspe_eval_test(rec_spublock ${XSPE_CORE} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/emitspu.lisp ${CMAKE_CURRENT_LIST_DIR}/spuloop.lisp ${CMAKE_CURRENT_LIST_DIR}/spublock.lisp)
# random straight pieces of the SPU's instructions, as SPU-EMIT-PLAN writes them and after SPU-TIDY, against their bodies
xspe_eval_test(rec_sputidy ${XSPE_CORE} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/emitspu.lisp ${CMAKE_CURRENT_LIST_DIR}/sputidy.lisp)
# the RSP's loads and stores in its DMEM out of aligned quadwords, at each of the 4096 addresses against the RSP's own
xspe_mips_files(rec_spumem_rsp rsp OFF)
xspe_eval_test(rec_spumem ${XSPE_CORE} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC} ${rec_spumem_rsp}
    ${PROJECT_SOURCE_DIR}/src/rec/package.lisp ${PROJECT_SOURCE_DIR}/src/rec/emitspu.lisp ${CMAKE_CURRENT_LIST_DIR}/spumem.lisp)
# the RSP's blocks written for the SPU by the kit's own recompiler (spukit.lisp): the bytes, and each block run against
# the RSP's own step and against genspu.lisp's program of the same words; then the writer lowered to C, whose bytes are
# the evaluator's
set(rec_spukit ${XSPE_CORE} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC} ${rec_spumem_rsp} ${PROJECT_SOURCE_DIR}/src/isel/guest-mips.lisp)
foreach(f package emitspu spujobs spuguest genspu regmap)
    list(APPEND rec_spukit ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
foreach(f rspspum hosts emit spurun vec space gen spurungen)
    list(APPEND rec_spukit ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
list(APPEND rec_spukit ${CMAKE_CURRENT_LIST_DIR}/spukitplans.lisp ${PROJECT_SOURCE_DIR}/src/rec/rspspu.lisp ${CMAKE_CURRENT_LIST_DIR}/spukitword.lisp)
set(rec_spukit_judge ${CMAKE_CURRENT_LIST_DIR}/rspstate.lisp ${CMAKE_CURRENT_LIST_DIR}/rspspu.lisp ${CMAKE_CURRENT_LIST_DIR}/spukitjudge.lisp)
xspe_eval_test(rec_spukit ${rec_spukit} ${CMAKE_CURRENT_LIST_DIR}/spukit.lisp ${rec_spukit_judge} ${CMAKE_CURRENT_LIST_DIR}/spukitrun.lisp)
xspe_lower_run(rec_spukitc rec_spukitc NO_ECL ${rec_spukit} ${CMAKE_CURRENT_LIST_DIR}/spukit.lisp)
# every form of an access at every place; genspu.lisp's programs with branches; and the plans, proved as a kit takes them
xspe_eval_test(rec_spuplaces ${rec_spukit} ${CMAKE_CURRENT_LIST_DIR}/spukit.lisp ${rec_spukit_judge} ${CMAKE_CURRENT_LIST_DIR}/spuplaces.lisp)
xspe_eval_test(rec_spugen ${rec_spukit} ${rec_spukit_judge} ${CMAKE_CURRENT_LIST_DIR}/rspmix.lisp ${CMAKE_CURRENT_LIST_DIR}/spugen.lisp)
xspe_eval_test(rec_spuplans ${XSPE_CORE} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC} ${rec_spumem_rsp} ${PROJECT_SOURCE_DIR}/src/isel/guest-mips.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spuplans.lisp)
set_tests_properties(rec_spuplans PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS} TIMEOUT 3600)
xspe_ctil_opts(TESTS rec_spuplans OPTS --workers ${XSPE_CTIL_WORKERS})
# and programs with branches, which grow piece by piece (spuprog.lisp), the same two ways
xspe_eval_test(rec_spuprog ${rec_spukit} ${CMAKE_CURRENT_LIST_DIR}/spuprog.lisp ${rec_spukit_judge} ${CMAKE_CURRENT_LIST_DIR}/spuprogrun.lisp)
xspe_lower_run(rec_spuprogc rec_spuprogc NO_ECL ${rec_spukit} ${CMAKE_CURRENT_LIST_DIR}/spuprog.lisp)
# the program that takes jobs on an SPU, written from their description (src/rec/spujobs.lisp): two devices' jobs, and the
# RSP's programs through it as a kit runs them
xspe_eval_test(rec_spujobs ${XSPE_CORE} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC} ${PROJECT_SOURCE_DIR}/src/rec/package.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/emitspu.lisp ${PROJECT_SOURCE_DIR}/src/rec/spujobs.lisp ${CMAKE_CURRENT_LIST_DIR}/spujobs.lisp)
xspe_eval_test(rec_spujobsrsp ${rec_spukit} ${CMAKE_CURRENT_LIST_DIR}/spukit.lisp ${rec_spukit_judge} ${CMAKE_CURRENT_LIST_DIR}/spujobsrsp.lisp)

if(NOT "ppc" IN_LIST XSPE_GUESTS)
    return()
endif()
set(rec_t ${CMAKE_CURRENT_LIST_DIR})
set(rec_core ${PROJECT_SOURCE_DIR}/src/rec)
# the x86-64 layer with the forms' shorter words it writes
set(rec_emitx86 ${PROJECT_SOURCE_DIR}/src/isa/x86/shortwords.lisp ${rec_core}/emitx86.lisp)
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
set(rec_lisp_pinned ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${isel_ppu_plans} ${rec_x86})
xspe_eval_test(rec_enc ${rec_lisp_pinned} ${rec_t}/enc.lisp)
# what a word of the N64's RSP writes as registers of an SPU (spuguest.lisp), against the RSP's own executor
xspe_mips_files(rec_spuguest_rsp rsp OFF)
xspe_eval_test(rec_spuguest ${XSPE_CORE} ${rec_spuguest_rsp} ${XSPE_ISEL_CORE} ${rec_core}/package.lisp ${rec_core}/spuguest.lisp
    ${rec_t}/spuguest.lisp)
# the A64 emitter's composite forms word by word (the halfword store with REV16, the 7-bit shifts, NEON/FP glue & pool), on any host
set(rec_a64emit_regmap)
xspe_rec_auto_regmap(rec_a64emit_regmap "${rec_auto_gen}" ppc a64)
xspe_eval_test(rec_a64emit ${XSPE_CORE} ${XSPE_PPC} ${XSPE_A64_EL0} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
    ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_A64} ${XSPE_ISEL_PPCA64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_a64emit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emita64.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/gena64.lisp ${rec_t}/a64emit.lisp)
set_tests_properties(rec_a64emit PROPERTIES PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_a64emit OPTS --workers ${XSPE_CTIL_WORKERS})
# A64 FEAT_LSE derived single-instruction atomics (rec-aot-emit-atomic on a78c) executed bit-exact on isa.a64
set(rec_a64lseemit_regmap)
xspe_rec_auto_regmap(rec_a64lseemit_regmap "${rec_auto_gen}" cbc a64)
xspe_eval_test(rec_a64lseemit ${XSPE_CORE} ${XSPE_CBC} ${XSPE_A64_A78C} ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_a64lseemit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emita64.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/gena64.lisp ${rec_t}/a64lseemit.lisp)
# A64 host FP mode switching (FPCR), chain-entry offset (+12 bytes), and :v128 trap check encoding
set(rec_fpmode_a64_regmap)
xspe_rec_auto_regmap(rec_fpmode_a64_regmap "${rec_auto_gen}" spu a64)
xspe_eval_test(rec_fpmode_a64 ${XSPE_CORE} ${XSPE_SPU} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_fpmode_a64_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emita64.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/gena64.lisp ${rec_core}/guest.lisp ${rec_t}/fpmodea64.lisp)
# AArch64 NEON JIT loop-idiom fast-path (emitidiom.lisp + emita64idiom.lisp) executed bit-exact on isa.a64
set(rec_a64idiom_regmap)
xspe_rec_auto_regmap(rec_a64idiom_regmap "${rec_auto_gen}" cbc a64)
xspe_eval_test(rec_a64_idiom ${XSPE_CORE} ${XSPE_CBC} ${XSPE_A64_EL0} ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_a64idiom_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emita64.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/idiom.lisp ${rec_core}/emita64idiom.lisp ${rec_core}/emitidiom.lisp
    ${rec_t}/a64idiom.lisp)
# RV64 host emitter (src/rec/emitrv64.lisp) and plan generator (src/rec/genrv64.lisp): executes emitted RV64G
# machine words through isa.rv64's interpreter and checks AOT hooks (thunk, atomics, indirect link, hcall)
xspe_rv64_files(rec_rv64emit_isa rv64g)
set(rec_rv64emit_regmap)
xspe_rec_auto_regmap(rec_rv64emit_regmap "${rec_auto_gen}" cbc rv64)
xspe_eval_test(rec_rv64emit ${XSPE_CORE} ${XSPE_CBC} ${rec_rv64emit_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_rv64emit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emitrv64.lisp ${rec_core}/gen.lisp ${rec_core}/genrv64.lisp ${rec_t}/rv64emit.lisp)
# RV64 direct block-to-block linking, cell repatch, and table probe executed bit-exact on isa.rv64
xspe_eval_test(rec_rv64_link ${XSPE_CORE} ${XSPE_CBC} ${rec_rv64emit_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_rv64emit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emitrv64.lisp ${rec_core}/gen.lisp ${rec_core}/genrv64.lisp ${rec_t}/rv64link.lisp)
# RV64 :word-64 loop-idiom kernels (tools/cbcaot/idiom.lisp) executed bit-exact through isa.rv64's interpreter
xspe_eval_test(rec_rv64_idiom ${XSPE_CORE} ${XSPE_CBC} ${rec_rv64emit_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${PROJECT_SOURCE_DIR}/src/lib/package.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_rv64emit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emitrv64.lisp ${rec_core}/gen.lisp ${rec_core}/genrv64.lisp
    ${rec_core}/elfout.lisp ${rec_core}/aot.lisp
    ${PROJECT_SOURCE_DIR}/tools/cbcaot/idiom.lisp ${rec_t}/rv64idiom.lisp)
# singles and doubles in RV64's 64-bit float registers (tools/cbcaot/fpreg.lisp): random float words on isa.rv64's
# interpreter against isa.cbc's
xspe_eval_test(rec_rv64_float ${XSPE_CORE} ${XSPE_CBC} ${rec_rv64emit_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${PROJECT_SOURCE_DIR}/src/lib/package.lisp ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_rv64emit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emitrv64.lisp ${rec_core}/gen.lisp ${rec_core}/genrv64.lisp
    ${rec_core}/elfout.lisp ${rec_core}/aot.lisp
    ${PROJECT_SOURCE_DIR}/tools/cbcaot/fpreg.lisp ${rec_t}/rv64float.lisp)
# PPC64 host emitter (src/rec/emitppc.lisp) and plan generator (src/rec/genppc.lisp): executes emitted PPC64
# big-endian machine words through isa.ppc's own interpreter (ppu-step/ppu-run)
xspe_ppc_files(rec_ppcemit_isa cell OFF)
set(rec_ppcemit_regmap)
xspe_rec_auto_regmap(rec_ppcemit_regmap "${rec_auto_gen}" cbc ppc)
xspe_eval_test(rec_ppcemit ${XSPE_CORE} ${XSPE_CBC} ${rec_ppcemit_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_ppcemit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emitppc.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/genppc.lisp ${rec_t}/ppcemit.lisp)
# the same under ELFv2: a build with the switch ppc-elfv2 (ppcelfv2.lisp)
xspe_eval_test(rec_ppcemit_elfv2 ${XSPE_CORE} ${rec_t}/ppcelfv2.lisp ${XSPE_CBC} ${rec_ppcemit_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_PPC}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_ppcemit_regmap} ${rec_core}/hosts.lisp ${rec_core}/emit.lisp
    ${rec_core}/emitppc.lisp ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/genppc.lisp ${rec_t}/ppcemit.lisp)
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
# the A64 pairs' plans, as isel_ppca64 and isel_spua64 read them (tests/isel/tests.cmake)
set(rec_a64_search_lisp ${isel_a64_search_lisp})
set(rec_a64_lisp ${rec_a64_search_lisp} ${rec_a64})
xspe_lower_run(rec_spua64 rec_spua64 NO_ECL
    PARTS "emit,spu-core,spu-ext,ppu"
    ${rec_a64_lisp} ${rec_t}/spua64.lisp)
set_tests_properties(rec_spua64 PROPERTIES TIMEOUT 3600 PROCESSORS ${XSPE_CTIL_WORKERS})
xspe_ctil_opts(TESTS rec_spua64 OPTS --workers ${XSPE_CTIL_WORKERS})
# the PPU's auto pair on A64 takes some 30000 s of search at a load of 20, an instruction up to 1000 s (vupklsh):
# 32 parts of one worker each, each well under the clock on a loaded machine; the SPU's the same
xspe_rec_sharded_search(rec_spua64_ppu_search 32 PAIR ppca64 TESTS rec_spua64 isel_ppca64 INPUT ${rec_a64_search_lisp})
xspe_rec_sharded_search(rec_spua64_spu_search 32 PAIR spua64 TESTS rec_spua64 isel_spua64 INPUT ${rec_a64_search_lisp})
# each SPU instruction's price on the CPU host and on the GPU, and programs
# priced whole at a job chain's parallelism (place.lisp), in the
# pinned selection: the prices are the same on any building CPU
# rec_place places code on the GPU, which needs a GPU model with a warp. The generic GPU model has none: it keeps only
# the parameters every measured card has, and the M5 gives no warp (src/isa/spirv/cost/generic.lisp). So this test
# takes a measured card's model in its place, the GT 1030's (gp108, warp 32)
list(TRANSFORM rec_lisp_pinned REPLACE "/spirv/cost/generic\\.lisp$" "/spirv/cost/nvidia/pascal/gp108.lisp"
    OUTPUT_VARIABLE rec_lisp_place)
set(rec_lisp_place ${rec_lisp_place} ${spugrv_grv})
xspe_eval_test(rec_place ${rec_lisp_place} ${rec_t}/place.lisp)
# the SPU plan search these two share (src/rec/spux86.lisp's define-rec-guest, in the pinned selection)
xspe_search_fixture(rec_search_pinned TESTS rec_enc INPUT ${rec_lisp_pinned})
# rec_place reads the GT 1030's GPU model in the generic one's place (above): its search is its own
xspe_search_fixture(rec_search_place TESTS rec_place INPUT ${rec_lisp_place})
foreach(_t rec_enc rec_place)
    set_property(TEST ${_t} APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
endforeach()
if(TEST rec_search_pinned)
    set_property(TEST rec_search_pinned APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
endif()
if(TEST rec_search_place)
    set_property(TEST rec_search_place APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
endif()
# the refusals below, on every host: the pinned selection in the build's mode (gen/build.lisp), whose warnings come
# before them as they come before the kit's
set(rec_lisp_pinned_mode ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86}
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
foreach(_t rec_regmapmix rec_regmapvec rec_lcodemach)
    set_property(TEST ${_t} APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
endforeach()
if(TEST rec_search_pinned_mode)
    set_property(TEST rec_search_pinned_mode APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
endif()
set(rec_spu ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_core}/package.lisp ${rec_core}/regmap.lisp
    ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp ${rec_t}/spuglue.lisp)
xspe_eval_test(rec_spuenc ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${rec_spu} ${rec_t}/spuenc.lisp)
# its SPU plan search (spuglue.lisp's, in the pinned selection)
xspe_search_fixture(rec_spuenc_search TESTS rec_spuenc INPUT ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${rec_spu})
# SPU channel call lowering (rdch, wrch, rchcnt) through spu.lisp: decode, block formation,
# stall/resume, outbound mbox, MFC DMA, halt, and lockstep checks against the interpreter
set(rec_spu_full ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86}
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86}
    ${rec_core}/package.lisp ${rec_core}/regmap.lisp)
xspe_rec_auto_regmap(rec_spu_full "${rec_auto_gen}" spu x86)
list(APPEND rec_spu_full
    ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp ${rec_core}/space.lisp
    ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/block.lisp ${rec_core}/lcode.lisp
    ${rec_core}/guest.lisp ${rec_core}/place.lisp ${rec_core}/spu.lisp)
xspe_eval_test(rec_spuchan ${rec_spu_full} ${rec_t}/spuchan.lisp)
# its SPU plan search (src/rec/spu.lisp's define-rec-guest)
xspe_search_fixture(rec_spuchan_search TESTS rec_spuchan INPUT ${rec_spu_full})
# each host's 128-bit moves name forms the x86 description has (vec.lisp)
xspe_eval_test(rec_vmoves ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_t}/vmoves.lisp)
# an instruction holding every scratch register asks for one more: the run stops, saying so
xspe_eval_test(rec_scratchfull ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/scratchfull.lisp)
xspe_eval_test(rec_scratchfullg ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/scratchfullg.lisp)
# a full constant pool stops the run with its counts
xspe_eval_test(rec_poolfull ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/poolfull.lisp)
xspe_eval_test(rec_poolreads ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_t}/poolreads.lisp)
# a block's room for its pool reads is the reads' own bound, not the values' (rec-room-p)
xspe_eval_test(rec_poolroom ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/block.lisp ${rec_core}/guest.lisp ${rec_t}/poolroom.lisp)
# a guest's barrier where its threads never run at once: native, and no host barrier (rec_order has the other build)
xspe_eval_test(rec_order_off ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/block.lisp ${rec_core}/guest.lisp ${rec_t}/orderoff.lisp)
# an EVEX form's shorter VEX word (src/isa/x86/shortwords.lisp, REC-SHORT-FORM): every pair run natively in both words, with
# registers, with a memory operand in the pool, and under a branch; in the pinned x86-64-v4 selection, so that its
# counts do not follow the building CPU
if(XSPE_REC_V4)
    xspe_lower_run(rec_shortwords rec_shortwords NO_ECL
        ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_V4} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp
        ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
        ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
        ${rec_t}/shortwords.lisp)
elseif(XSPE_HOST STREQUAL "x86")
    message(STATUS "rec_shortwords not registered: the building CPU's features (XSPE_X86_FEATURES) lack x86-64-v4's")
endif()
# host FP mode state machine, (host-mode ...) guards, :v128 traps, and cold-end exact fallback executed natively on x86-64
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64)$")
    xspe_lower_run(rec_fpmode rec_fpmode NO_ECL
        ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86}
        ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp
        ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
        ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
        ${rec_t}/fpmode.lisp)
endif()
# a covered instruction the map cannot hold says so, with the numbers
xspe_eval_test(rec_unfit ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/unfitm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/unfit.lisp)
# a variant past the scratch registers and the pool through the state's spill area
xspe_eval_test(rec_spill ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/spill.lisp)
# how the emitter computes a variant's plans: the subplans it computes once, the order of the operands and the
# writes, no read of guest memory made twice
set(rec_plans_lisp ${XSPE_CORE} ${XSPE_PPC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp)
xspe_rec_auto_regmap(rec_plans_lisp "${rec_auto_gen}" ppc x86)
list(APPEND rec_plans_lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
    ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_t}/plans.lisp)
xspe_eval_test(rec_plans ${rec_plans_lisp})
# which operands of a form may be read from the pool
xspe_eval_test(rec_poolops ${XSPE_CORE} ${XSPE_SPU} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${rec_core}/package.lisp
    ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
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
    if(kit_plans_ppcx86 AND XSPE_PPC_MODEL STREQUAL "cell" AND NOT XSPE_PPC_BUS)
        set(rec_plans ${kit_plans_ppcx86})
        # the kit's plans are searched in the build's selection (its mode: an hle build leaves FPSCR's flags
        # out of the float instructions, which its plans then compute alone): the interpreter they run against reads it too
        set(rec_build ${XSPE_BUILD_LISP})
    endif()
    # what the kit loads before the recompiler: the plans it makes ahead, then src/isel/recplans.lisp, which keeps
    # them and searches the SPU's
    set(rec_isel ${XSPE_CORE} ${rec_build} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${rec_plans} ${XSPE_ISEL_RECPLANS})
    set(rec_lisp_build ${rec_isel} ${XSPE_REC})
    # the plans recplans.lisp keeps, which the recompiler's call takes as they are, with no second search
    if(XSPE_ISEL_RECPLANS)
        xspe_eval_test(rec_recplans ${rec_isel} ${rec_t}/recplans.lisp)
    endif()
    xspe_lower_run(rec_diff rec_diff ${rec_lisp_build} ${rec_t}/needs.lisp ${rec_t}/diff.lisp)
    # the bytes of rec_diff's blocks and of rec_spuvec's, hashed (bytes.lisp): the golden files name each block a
    # change of the host layer touches. In the rec_bytes tests' pinned x86 selection (XSPE_X86_BYTES,
    # tests/CMakeLists.txt), so not with the kit's plans (searched in the build's) nor its mode: their own search,
    # each with its fixture
    if(XSPE_REC_BYTES)
        set(rec_bytes_isel ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV} ${XSPE_X86_BYTES} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${XSPE_ISEL_RECPLANS})
        xspe_lower_run(rec_bytes_ppu rec_bytes_ppu NO_ECL ONLY "^bytes " ${rec_bytes_isel} ${XSPE_REC} ${rec_t}/bytes.lisp
            ${rec_t}/needs.lisp ${rec_t}/diff.lisp)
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
        list(APPEND rec_spillsat_ppu_lisp ${rec_core}/hosts.lisp ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp
            ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/spillsat.lisp ${rec_t}/spillsatppu.lisp)
        xspe_eval_test(rec_spillsat_ppu ${rec_spillsat_ppu_lisp})
        xspe_search_fixture(rec_spillsat_ppu_search TESTS rec_spillsat_ppu INPUT ${rec_bytes_isel})
    endif()
    # PPU code-cache invalidation (os-code-gone: PRX unload/reload at a reclaimed address, chained blocks,
    # and lwarx/stwcx./mfocrf/bctrl lock-free queue parity against the interpreter)
    xspe_lower_run(rec_ppccodegone rec_ppccodegone ${rec_isel} ${rec_t}/ppclv2.lisp ${XSPE_REC} ${rec_t}/ppccodegone.lisp)
    # PPU guarded devirtualisation (src/rec/devirt.lisp, src/rec/guest.lisp, ppcdevirtfold.lisp):
    # ppc64-elf OPD virtual calls (proven direct, guarded on vptr with match & mismatch, guarded on
    # slot with match & mismatch, code invalidation, link-cell exhaustion) against the PPU interpreter
    set(rec_ppc_devirt_lisp ${rec_isel} ${rec_t}/ppclv2.lisp ${XSPE_REC})
    list(FIND rec_ppc_devirt_lisp ${rec_core}/ppc.lisp _rec_ppc_at)
    if(_rec_ppc_at LESS 0)
        message(FATAL_ERROR "rec_ppc_devirt: XSPE_REC has no src/rec/ppc.lisp to put the fold before")
    endif()
    list(INSERT rec_ppc_devirt_lisp ${_rec_ppc_at} ${rec_t}/ppcdevirtfold.lisp)
    xspe_lower_run(rec_ppc_devirt rec_ppc_devirt NO_ECL ${rec_ppc_devirt_lisp} ${rec_t}/ppcdevirt.lisp)
    set_tests_properties(rec_ppc_devirt PROPERTIES ${xspe_rec_props})
    xspe_ctil_opts(TESTS rec_ppc_devirt OPTS --workers ${xspe_rec_workers})
    # four host threads run one program's blocks at once, translating them as they meet them
    xspe_lower_run(rec_threads rec_threads ${rec_lisp_build} ${rec_t}/threads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # what sync, lwsync and isync order between two threads on two host threads: outcomes that may never come, counted
    # (no ECL: each thread waits for the other). With the build's own switches: where its guest threads never run at
    # once a barrier is nothing, and the lle has its own (ps3_hwsmp)
    if(XSPE_THREADS_HOST AND XSPE_MACHINE STREQUAL "ps3" AND NOT XSPE_MODE STREQUAL "lle")
        # the PPU's commands, PUT, GET and semaphores against the RSX's command processor
        xspe_lower_run(rec_order_rsx rec_order_rsx NO_ECL ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV}
            ${XSPE_X86_BUILD} ${XSPE_RSX} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start}
            ${XSPE_ISEL_PPCX86} ${XSPE_ISEL_SPUX86} ${rec_plans} ${XSPE_ISEL_RECPLANS} ${XSPE_REC} ${rec_t}/rsxorder.lisp
            ${rec_t}/threads.h ${rec_t}/threads.c)
        xspe_lower_run(rec_order rec_order NO_ECL ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV}
            ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86}
            ${XSPE_ISEL_SPUX86} ${rec_plans} ${XSPE_ISEL_RECPLANS} ${XSPE_REC} ${rec_t}/order.lisp ${rec_t}/threads.h
            ${rec_t}/threads.c)
        # the same with an SPU's DMA for one of the two: the MFC's barriers, fence and barrier bits, GETLLAR
        xspe_lower_run(rec_order_spu rec_order_spu NO_ECL ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV}
            ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_X86} ${isel_ppu_start} ${XSPE_ISEL_PPCX86}
            ${XSPE_ISEL_SPUX86} ${rec_plans} ${XSPE_ISEL_RECPLANS} ${XSPE_REC} ${rec_t}/spuorder.lisp ${rec_t}/threads.h
            ${rec_t}/threads.c)
    endif()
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
        ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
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
        ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
        ${rec_t}/spuglue.lisp ${rec_t}/spuvec.lisp)
    xspe_search_fixture(rec_spuvecfl_search TESTS rec_spuvecfl INPUT ${rec_spufl_search})
    # the same on the double-precision instructions alone, in an hle build: each on every pair of edge doublewords,
    # to nearest natively and, the arithmetic, with the FPSCR's modes toward zero (the seed's test, the interpreter); the
    # model with the optional compares and dftsv (pxc8i), so that theirs are proved too
    set(rec_spud_search ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/../isa/spu/hlebuild.lisp ${XSPE_SPU_PXC8I} ${XSPE_X86_BUILD}
        ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_SPUX86} ${rec_t}/spudouble.lisp)
    xspe_lower_run(rec_spuvecd rec_spuvecd ${rec_spud_search}
        ${rec_core}/package.lisp ${rec_core}/regmap.lisp ${rec_t}/spuvecm.lisp ${rec_core}/hosts.lisp
        ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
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
            ${rec_core}/emit.lisp ${rec_emitx86} ${rec_core}/vec.lisp ${rec_core}/space.lisp ${rec_core}/gen.lisp ${rec_core}/genx86.lisp ${rec_core}/guest.lisp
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
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_SPIRV};${XSPE_X86_BUILD};${XSPE_RSX};${XSPE_LV2};${XSPE_LOADER};${XSPE_ISEL_CORE};${XSPE_ISEL_SPV};${XSPE_ISEL_X86};${XSPE_ISEL_PPCX86};${XSPE_ISEL_SPUX86};${rec_plans};${XSPE_REC};${rec_t}/disc.lisp"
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
    # block.lisp's table keyed by address: two keys with one home slot, a drop's tombstone, and a drop of every
    # block that empties the slots its list holds alone (blkhash.lisp)
    xspe_lower_run(rec_blkhash rec_blkhash ${rec_lisp_build} ${rec_t}/blkhash.lisp)
    # the same table under drops: a dropped block's slot is used again, so one block put in 5,000 times keeps one
    # slot, and a probe's length follows the blocks alive (blkreuse.lisp); lookups on three host threads meanwhile
    xspe_lower_run(rec_blkreuse rec_blkreuse ${rec_lisp_build} ${rec_t}/blkreuse.lisp)
    xspe_lower_run(rec_blkreuse_threads rec_blkreuse_threads ${rec_lisp_build} ${rec_t}/blkreusethreads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # block.lisp's O(1) incremental reverse-link unlinking, overflow fallback, and reset state (unlink.lisp)
    xspe_lower_run(rec_unlink rec_unlink ${rec_lisp_build} ${rec_t}/unlink.lisp)
    # the same table found, filled and written by four host threads at once
    xspe_lower_run(rec_lcode_threads rec_lcode_threads ${rec_lisp_build} ${rec_t}/lcodethreads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # the SPU recompiled (spux86.lisp) against interpreted: every slot of the
    # state after each program, and each block in lockstep
    xspe_lower_run(rec_spudiff rec_spudiff ${rec_lisp_build} ${rec_t}/spudiff.lisp)
    # SPU block links survive writes to other pages and break on writes to either page of their target
    xspe_lower_run(rec_spupagelinks rec_spupagelinks ${rec_lisp_build} ${rec_t}/spupagelinks.lisp)
    # four SPUs' blocks run, translated and found by content on four host threads at once
    xspe_lower_run(rec_sputhreads rec_sputhreads ${rec_lisp_build} ${rec_t}/sputhreads.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # 8 host threads (4 PPU + 4 SPU) stress-testing lock-free parallel compilation, deduplication,
    # lock-free link patching, table probe, and rec-reset + code rewrite
    xspe_lower_run(rec_parcompile rec_parcompile ${rec_lisp_build} ${rec_t}/parcompile.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
    # direct block-to-block linking: static-target classification, 2-way conditional diamond,
    # direct call/return chaining, cold back-edge pre-linking, and reverse-link unlinking (link.lisp)
    xspe_lower_run(rec_link rec_link ${rec_lisp_build} ${rec_t}/link.lisp)

    # the SPU plan search these tests share (src/isel/recplans.lisp's, or src/rec/spux86.lisp's define-rec-guest
    # in a build without it; docs/isel.md, "The search cache")
    set(rec_search_tests rec_diff rec_ppccodegone rec_threads rec_lcode rec_lcode_threads rec_spudiff rec_spupagelinks rec_sputhreads rec_parcompile rec_link)
    if(XSPE_ISEL_RECPLANS)
        xspe_search_fixture(rec_search TESTS rec_recplans ${rec_search_tests} INPUT ${rec_isel})
    else()
        xspe_search_fixture(rec_search TESTS ${rec_search_tests} INPUT ${rec_lisp_build})
    endif()
else()
    message(STATUS "rec x86-64 execution tests not registered: host processor is ${CMAKE_SYSTEM_PROCESSOR}, XSPE_HOST=${XSPE_HOST}")
endif()
# rec_order on an A64 host, whose order is weaker than x86-64's: there each of its outcomes can come. With the plans the
# kit makes ahead, as their search takes hours
if(XSPE_REC AND XSPE_HOST STREQUAL "a64" AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64)$" AND kit_plans_ppca64
        AND XSPE_THREADS_HOST AND XSPE_MACHINE STREQUAL "ps3" AND NOT XSPE_MODE STREQUAL "lle")
    xspe_lower_run(rec_order rec_order NO_ECL ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_SPIRV}
        ${XSPE_A64} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SPV} ${XSPE_ISEL_A64} ${isel_ppu_start} ${XSPE_ISEL_PPCA64}
        ${XSPE_ISEL_SPUA64} ${kit_plans_ppca64} ${kit_plans_spua64} ${XSPE_ISEL_RECPLANS} ${XSPE_REC}
        ${rec_t}/order.lisp ${rec_t}/threads.h ${rec_t}/threads.c)
endif()
