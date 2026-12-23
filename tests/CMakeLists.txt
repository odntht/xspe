# SPDX-License-Identifier: GPL-3.0-or-later
string(TOUPPER ${XSPE_PREFIX} XSPE_ENV_PREFIX)

# Golden tests: what ctil prints against checked-in files (tests/goldcmp.cmake).
# -DXSPE_ACCEPT=ON makes them write the files instead (then
# ctest -L golden; see docs/tests.md). The golden files hold the output of
# the default build selection (src/files.cmake); a build that selects other
# models points XSPE_GOLDEN_DIR at its own directory and accepts there.
option(XSPE_ACCEPT "golden tests write their golden files instead of comparing" OFF)
set(XSPE_GOLDEN_DIR ${CMAKE_CURRENT_SOURCE_DIR}/golden CACHE PATH "the golden files of the xspe_eval_test / xspe_lower_test tests")
set(xspe_golden_args -DACCEPT=${XSPE_ACCEPT} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${PROJECT_BINARY_DIR})
# The Vulkan limits of the tests that print what depends on them (the format
# plans, the presenter's trace, the SPIR-V of the RSX's programs, the frames
# the GPU tests draw), the same in every build: XSPE_VK_PINNED is XSPE_VK with
# them, XSPE_VK_PINNED_CC_ARG the C compiler with their vklimits.h
# (cmake/vklimits.cmake).
set(xspe_vk_test_limits spec)
xspe_vk_pinned(XSPE_VK_PINNED ${xspe_vk_test_limits})
# ... and a dynamic build's (docs/build-models.md, "GPU"): the spec's values for the Lisp, the run's device in
# vklimits.h; the GPU tests that run it are the *_dyn ones (tests/present/tests.cmake)
xspe_vk_pinned(XSPE_VK_PINNED_DYN dynamic)
file(MAKE_DIRECTORY ${PROJECT_BINARY_DIR}/tests/golden)
include(${PROJECT_SOURCE_DIR}/cmake/rsp.cmake)

# ctil's options for each test, which ctil reads from no environment variable (docs/ctil.md, "Usage"): a test
# that runs ctil names its own response file, ctil @${xspe_ctil_optdir}/<test>.rsp (or gives a script
# -DCTIL_OPTS=@... , which the script puts after CTIL). Each file holds the build's (cmake/searchcache.cmake's
# ctil.rsp: the search cache), then what xspe_ctil_opts gave the test; the end of this file writes them all.
set(xspe_ctil_optdir ${CMAKE_CURRENT_BINARY_DIR}/ctilopts)
# xspe_ctil_opts(TESTS test... OPTS option...): OPTS added to each test's ctil options (--workers N, --gc-stress N)
function(xspe_ctil_opts)
    cmake_parse_arguments(co "" "" "TESTS;OPTS" ${ARGN})
    foreach(t IN LISTS co_TESTS)
        set_property(GLOBAL APPEND PROPERTY xspe_ctil_opts_${t} ${co_OPTS})
    endforeach()
endfunction()
# ctil's run cache (cmake/ctilcache.cmake) and the C compiler's launcher (cmake/ccache.cmake) for every test that runs
# ctil or compiles the C it emits: xspe_test_caches gives a script both (-DRUN_CACHE, -DRUN_CACHE_MAX and
# -DCC_LAUNCHER, which tests/caches.cmake reads), and xspe_ctil_cache_args (cmake/ctilcache.cmake) goes after the mode
# of a test that runs ctil itself. -DRUN_CACHE=OFF when the build keeps no runs, and in a test that runs ctil without
# the cache on purpose (it tests a cache); ci_ctil_cache (tools/ci/check-ctil-cache.py) finds a test that gives
# neither. xspe_lowcmp_cache is the same, the name the lowered tests (tests/lowcmp.cmake) give it.
if(xspe_ctil_cache)
    set(xspe_test_caches -DRUN_CACHE=${xspe_ctil_cache} -DRUN_CACHE_MAX=${XSPE_CTIL_CACHE_MAX})
else()
    set(xspe_test_caches -DRUN_CACHE=OFF)
endif()
string(REPLACE ";" "\\;" xspe_cc_launcher_esc "${CMAKE_C_COMPILER_LAUNCHER}")
list(APPEND xspe_test_caches "-DCC_LAUNCHER=${xspe_cc_launcher_esc}")
set(xspe_lowcmp_cache "${xspe_test_caches}")
if(XSPE_SYNC_HOST_IS STREQUAL "nt_raw")
    list(APPEND xspe_lowcmp_cache -DSYNC_HOST=nt_raw)
endif()
if(XSPE_WAIT_HOST_IS STREQUAL "nt_raw")
    list(APPEND xspe_lowcmp_cache -DWAIT_HOST=nt_raw)
endif()

# The ECL oracle (off by default): every xspe_eval_test and xspe_lower_test
# also runs as <name>_ecl, the same files loaded in ECL, which must print the
# same; plus the tests that only exist in ECL (loader_disc, the autotests).
# ECL is the reference Common Lisp: where it and ctil differ, ctil is wrong.
option(XSPE_ECL_ORACLE "also cross-check ctil against ECL (*_ecl tests, loader_disc, auto_*)" OFF)
if(XSPE_ECL_ORACLE)
    find_program(XSPE_ECL ecl)
    if(NOT XSPE_ECL)
        message(FATAL_ERROR "XSPE_ECL_ORACLE=ON needs ecl (XSPE_ECL)")
    endif()
endif()

# ctil_golden(name mode expected input...): ctil MODE over the inputs, its
# output and exit status against EXPECTED (ctil's own reader, evaluator and
# rejection tests, whose golden files sit beside their inputs).
function(ctil_golden name mode expected)
    add_test(NAME ${name}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/${name}.rsp "-DMODE=${mode}" "-DINPUT=${ARGN}"
            -DEXPECTED=${expected} -DGOT=${name}.out ${xspe_golden_args} -P ${xspe_tests}/golden.cmake)
    set_tests_properties(${name} PROPERTIES LABELS golden)
    # the files it evaluates, in order: what a search fixture it requires must read first (xspe_search_fixture);
    # kept at configure time only, not written into the test's properties
    set_property(GLOBAL PROPERTY xspe_input_${name} "${ARGN}")
endfunction()
set(xspe_tests ${CMAKE_CURRENT_SOURCE_DIR})
# the SPU's description under the model with SPU ISA 1.2's optional double-precision instructions (pxc8i), whatever
# the build's XSPE_SPU_MODELS: for the tests of those five, which a PS3's SPU (cbe) does not have
xspe_isa_with_models(XSPE_SPU_PXC8I spu ${PROJECT_SOURCE_DIR}/src/isa/spu pxc8i ${XSPE_SPU})

# ctil's reader and evaluator: what they accept (small programs and their
# output) and what they reject (the error and exit status).
foreach(t basic)
    ctil_golden(reader_${t} --read ${xspe_tests}/reader/${t}.out ${xspe_tests}/reader/${t}.lisp)
endforeach()
file(GLOB reader_rejects RELATIVE ${xspe_tests}/reader ${xspe_tests}/reader/err_*.lisp)
foreach(f ${reader_rejects})
    get_filename_component(t ${f} NAME_WE)
    ctil_golden(reader_${t} --read ${xspe_tests}/reader/${t}.out ${xspe_tests}/reader/${f})
endforeach()
foreach(t basic package menv shadow native estack coerce exits closures circle bounds ival strgc readeval fmtflt seqpos seqlist setops hashdag hashspread keylong)
    ctil_golden(eval_${t} --eval ${xspe_tests}/eval/${t}.out ${xspe_tests}/eval/${t}.lisp)
    if(XSPE_ECL_ORACLE)
        add_test(NAME eval_${t}_ecl
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/eval_${t}_ecl.rsp -DECL=${XSPE_ECL}
                -DINPUT=${xspe_tests}/eval/${t}.lisp -P ${xspe_tests}/eclcmp.cmake)
        set_tests_properties(eval_${t}_ecl PROPERTIES LABELS oracle)
    endif()
endforeach()
# a list of 100000 into an array walks the list once (a second); ELT from its head for each element (N^2) took
# over a minute
set_tests_properties(eval_seqlist PROPERTIES TIMEOUT 30)
# 200000 integer keys of a stride of 4096 and 100000 float keys in a few seconds; a slot from the hash's low
# bits put each in one cluster of probes (N^2: most of a minute)
set_tests_properties(eval_hashspread PROPERTIES TIMEOUT 30)
# REMOVE-DUPLICATES of 100000 elements and the set functions on lists of 50000, by hash tables, in seconds; a
# MEMBER for each element (N^2/2 for 100000) took hours
set_tests_properties(eval_setops PROPERTIES TIMEOUT 30)
# the same, collecting every 2000 conses: a cons of the evaluator's stack kept by a heap object
# or a root stops ctil there
ctil_golden(eval_estack_gc --eval ${xspe_tests}/eval/estack.out ${xspe_tests}/eval/estack.lisp)
xspe_ctil_opts(TESTS eval_estack_gc OPTS --gc-stress 2000)
# and every 300 objects: an object the compiler keeps only as its index (the kind's bits masked off) or as
# a field's address is still kept by the scan of the C stack
foreach(t basic native coerce ival)
    ctil_golden(eval_${t}_gc --eval ${xspe_tests}/eval/${t}.out ${xspe_tests}/eval/${t}.lisp)
    set_tests_properties(eval_${t}_gc PROPERTIES TIMEOUT 300)
    xspe_ctil_opts(TESTS eval_${t}_gc OPTS --gc-stress 300)
endforeach()
# and at every allocation: a string made from storage that only the call making it still reads (FORMAT NIL's
# stream, #806) is copied before the collection its object's making may run
ctil_golden(eval_strgc_gc --eval ${xspe_tests}/eval/strgc.out ${xspe_tests}/eval/strgc.lisp)
set_tests_properties(eval_strgc_gc PROPERTIES TIMEOUT 300)
xspe_ctil_opts(TESTS eval_strgc_gc OPTS --gc-stress 1)
# ctil's own primitive: no ECL oracle
ctil_golden(eval_fnlambda --eval ${xspe_tests}/eval/fnlambda.out ${xspe_tests}/eval/fnlambda.lisp)
# %INPUT-DIGEST over what an evaluation read, and the cache's file reads and writes (tools/btil/src/digest.c);
# the digest the same from the ctil of another tree (ctil_moved: tools/btil/src/paths.c). This test and the ctil
# tests below give -DRUN_CACHE=OFF (tests/caches.cmake): they test a cache, a profile or ctil's command line, each
# run as it runs without the run cache
get_property(xspe_ctil_id_files GLOBAL PROPERTY xspe_ctil_id_files)
add_test(NAME eval_digest COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DID_FILES=${xspe_ctil_id_files}" -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/eval_digest.rsp -DMOVED=$<TARGET_FILE:ctil_moved>
    $<$<TARGET_EXISTS:ctil3>:-DOTHER=$<TARGET_FILE:$<IF:$<TARGET_EXISTS:ctil3>,ctil3,ctil>>> -DOUT=${CMAKE_CURRENT_BINARY_DIR}/digest -P ${xspe_tests}/eval/digest.cmake)
# ctil --cache (tools/btil/src/runcache.c): a run kept and taken gives the bytes of a run without a cache
if(CMAKE_HOST_UNIX OR CMAKE_HOST_WIN32)
    add_test(NAME eval_runcache COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/eval_runcache.rsp -DMOVED=$<TARGET_FILE:ctil_moved>
        "-DCORE=${XSPE_CORE}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/runcache -P ${xspe_tests}/eval/runcache.cmake)
    # a bulk plan run's keys (cmake/isplans.cmake) hold no path of its tree: another tree takes the run
    add_test(NAME ctil_bulkcache COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF
        -DISPLANS=${PROJECT_SOURCE_DIR}/cmake/isplans.cmake -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bulkcache
        -P ${xspe_tests}/ctil/bulkcache.cmake)
    add_test(NAME eval_lowcmp_parts COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/eval_lowcmp_parts.rsp
        -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}" -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DLOWCMP=${xspe_tests}/lowcmp.cmake
        "-DCORE=${XSPE_CORE}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lowcmp_parts -P ${xspe_tests}/eval/lowcmp_parts.cmake)
endif()
# ctil --profile (tools/btil/src/prof.c): the Lisp functions' CPU time, in ctil and in its workers (SIGPROF: not Windows)
if(NOT WIN32)
    add_test(NAME eval_profile COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/eval_profile.rsp
        "-DCORE=${XSPE_CORE}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/profile -P ${xspe_tests}/eval/profile.cmake)
    # samples of 10 ms, as FreeBSD gives them at kern.hz=100: each weighs its CPU time, not 1 ms
    add_test(NAME eval_profile_tick COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/eval_profile.rsp
        "-DCORE=${XSPE_CORE}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/profile_tick -DUS=10000 -P ${xspe_tests}/eval/profile.cmake)
endif()
# ctil @response-file expansion (tools/btil/src/main.c): quoting, nested @files, >32KB Windows cmdlines with workers, and errors
add_test(NAME ctil_rspfile COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/ctil_rspfile.rsp
    "-DCORE=${XSPE_CORE}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/rspfile -P ${xspe_tests}/eval/rspfile.cmake)
# ctil scoped package aliasing (--package-alias / --package-alias-clear, #3592): --eval, --emit, @rsp, --cache, errors
add_test(NAME ctil_pkg_alias COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
    -DCTIL_OPTS=@${xspe_ctil_optdir}/ctil_pkg_alias.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
    -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute "-DCORE=${XSPE_CORE}"
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/pkg_alias -P ${xspe_tests}/eval/pkg_alias.cmake)
file(GLOB eval_rejects RELATIVE ${xspe_tests}/eval ${xspe_tests}/eval/err_*.lisp)
foreach(f ${eval_rejects})
    get_filename_component(t ${f} NAME_WE)
    ctil_golden(eval_${t} --eval ${xspe_tests}/eval/${t}.out ${xspe_tests}/eval/${f})
endforeach()
# a macro defined again in another file, here another package's inherited through :use (#382)
ctil_golden(eval_err_macro_again --eval ${xspe_tests}/eval/macro_again.out
    ${xspe_tests}/eval/macro_again_a.lisp ${xspe_tests}/eval/macro_again_b.lisp)
# a function or a variable defined again in another file (#798): refused, both files named; a hook defined again
# under its notinline mark taken
ctil_golden(eval_err_defun_again --eval ${xspe_tests}/eval/defun_again.out
    ${xspe_tests}/eval/defun_again_a.lisp ${xspe_tests}/eval/defun_again_b.lisp)
ctil_golden(eval_err_defvar_again --eval ${xspe_tests}/eval/defvar_again.out
    ${xspe_tests}/eval/defvar_again_a.lisp ${xspe_tests}/eval/defvar_again_b.lisp)
# a DEFUN over another file's macro, or a DEFMACRO over its function (#867): refused, both places named
ctil_golden(eval_err_defun_over_macro --eval ${xspe_tests}/eval/defun_over_macro.out
    ${xspe_tests}/eval/defun_over_macro_a.lisp ${xspe_tests}/eval/defun_over_macro_b.lisp)
ctil_golden(eval_err_defmacro_over_defun --eval ${xspe_tests}/eval/defmacro_over_defun.out
    ${xspe_tests}/eval/defmacro_over_defun_a.lisp ${xspe_tests}/eval/defmacro_over_defun_b.lisp)

# Machine-description files: ctil --eval against tests/golden/<name>.out,
# and against ECL under XSPE_ECL_ORACLE (<name>_ecl).
#
# Tests that run the recompiler's machine code (rec_diff, rec_bench,
# rec_disc, and each guest's recompiled-against-interpreted run in
# tests/rec/tests.cmake: rec_vr4300_x86, rec_cbc_x86 ...) take
# the build's own x86 selection, XSPE_X86_BUILD: its cost model and the
# building CPU's features, so they run the code the kit runs and no form
# the CPU lacks (an AVX-512 form on a CPU without it is an illegal
# instruction). Those of them whose golden lines follow the plans' coverage
# pin a psABI level instead (the rec_bytes tests x86-64-v3; rec_spuvec,
# rec_spuvecdl and rec_a64_x86 x86-64-v4: below).
# Every other test pins the selection the golden files were made with: generic
# cost models, of no one machine (x86v4, the generic x86-64-v4 model with the
# MCA parameters whole plans are priced with, src/isa/x86/cost/x86v4.lisp;
# core's generic-cpu has none; the median of the measured GPUs,
# src/isa/spirv/cost/generic.lisp) and a CPU with every feature
# (src/isa/x86/hostall.lisp), so that printed plans and costs do not change
# with the machine.
if(NOT DEFINED XSPE_X86)
    include(${PROJECT_SOURCE_DIR}/src/files.cmake)
endif()
set(XSPE_X86_BUILD ${XSPE_X86})
set(XSPE_COST_CPU x86v4)
set(XSPE_COST_GPU generic)
set(XSPE_HOST_CPU_LISP ${PROJECT_SOURCE_DIR}/src/isa/x86/hostall.lisp)
include(${PROJECT_SOURCE_DIR}/src/files.cmake)
# The x86-64 and flat IA-32 tests are the flat guests': a machine's bus and system level (x86-bus, x86-sys,
# i386-bus, i386-sys: the Q35 PC, Xbox) change the forms and the step, so a build with them lists the flat files
# again without
set(XSPE_I386_MACHINE ${XSPE_I386})
if(XSPE_X86_BUS OR XSPE_X86_SYSTEM OR XSPE_I386_BUS OR XSPE_I386_SYSTEM)
    set(xspe_lisp_kept ${XSPE_LISP})
    set(xspe_x86_bus_kept ${XSPE_X86_BUS})
    set(xspe_x86_sys_kept ${XSPE_X86_SYSTEM})
    set(xspe_i386_bus_kept ${XSPE_I386_BUS})
    set(xspe_i386_sys_kept ${XSPE_I386_SYSTEM})
    set(XSPE_X86_BUS OFF)
    set(XSPE_X86_SYSTEM OFF)
    set(XSPE_I386_BUS OFF)
    set(XSPE_I386_SYSTEM OFF)
    set(XSPE_LISP)
    include(${PROJECT_SOURCE_DIR}/src/isa/x86/files.cmake)
    set(XSPE_X86 ${XSPE_LISP})
    set(XSPE_LISP ${xspe_lisp_kept})
    set(XSPE_X86_BUS ${xspe_x86_bus_kept})
    set(XSPE_X86_SYSTEM ${xspe_x86_sys_kept})
    set(XSPE_I386_BUS ${xspe_i386_bus_kept})
    set(XSPE_I386_SYSTEM ${xspe_i386_sys_kept})
endif()
# xspe_x86_level(LEVEL WHO FILES OK): the x86 selection of a level of the x86-64 psABI, as a build model names it
# (cmake/buildmodel.cmake): x86-64-v<LEVEL>'s features (a generated hostv<LEVEL>.lisp, "WHO CPU") and the x86v<LEVEL> cost
# model, in FILES; OK on when the building CPU has the level's features, so that a test that runs its code can
# run it. Off (FILES empty) on a host that is not x86 or a CPU without them
function(xspe_x86_level level who files ok)
    set(${ok} OFF PARENT_SCOPE)
    set(${files} "" PARENT_SCOPE)
    if(NOT XSPE_HOST STREQUAL "x86")
        return()
    endif()
    if(NOT xspe_x86_level_${level})
        message(FATAL_ERROR "tests/CMakeLists.txt: no xspe_x86_level_${level} (cmake/buildmodel.cmake)")
    endif()
    if(NOT xspe_hc_features STREQUAL "all")
        foreach(f ${xspe_x86_level_${level}})
            if(NOT f IN_LIST xspe_hc_features)
                return()
            endif()
        endforeach()
    endif()
    list(TRANSFORM xspe_x86_level_${level} PREPEND ":" OUTPUT_VARIABLE kw)
    list(JOIN kw " " kw)
    set(text ";;;; hostv${level}.lisp - ${who} CPU: x86-64-v${level} (tests/CMakeLists.txt). GENERATED at configure time.
(in-package :isa.x86)
(defmodel host :family x86 :isa x86 :role :host :vendor \"any\" :cpu-family 0 :cpu-model 0 :march \"x86-64-v${level}\"
  :source \"x86-64-v${level}\" :features (${kw}))
")
    set(f ${XSPE_GEN_DIR}/hostv${level}.lisp)
    set(old "")
    if(EXISTS ${f})
        file(READ ${f} old)
    endif()
    if(NOT old STREQUAL "${text}")
        file(WRITE ${f} "${text}")
    endif()
    set(XSPE_COST_CPU x86v${level})
    set(XSPE_HOST_CPU_LISP ${f})
    set(XSPE_X86_BUS OFF)
    set(XSPE_X86_SYSTEM OFF)
    set(XSPE_I386_BUS OFF)
    set(XSPE_I386_SYSTEM OFF)
    set(XSPE_LISP)
    include(${PROJECT_SOURCE_DIR}/src/isa/x86/files.cmake)
    set(${files} ${XSPE_LISP} PARENT_SCOPE)
    set(${ok} ON PARENT_SCOPE)
endfunction()
# The rec_bytes tests (tests/rec/tests.cmake, tests/rec/bytes.lisp) hash the host bytes of blocks they run, so they
# can take neither the building CPU's selection (its features and cost model change the bytes from one machine to
# the next) nor hostall's (no CPU runs every form). They pin x86-64-v3 instead, XSPE_X86_BYTES. A building CPU
# without the level registers none of them (XSPE_REC_BYTES off).
xspe_x86_level(3 "the rec_bytes tests'" XSPE_X86_BYTES XSPE_REC_BYTES)
if(XSPE_HOST STREQUAL "x86" AND NOT XSPE_REC_BYTES)
    message(STATUS "rec_bytes tests not registered: the building CPU's features (XSPE_X86_FEATURES) lack x86-64-v3's")
endif()
# The rec tests that print what recompiled code did against the interpreter on golden lines, with the AVX-512
# plans in them (rec_spuvec, rec_spuvecdl, rec_a64_x86): those lines follow the plans' coverage, so they pin
# x86-64-v4 and the x86v4 cost model, XSPE_X86_V4, not the building CPU's selection. A building CPU without the
# level registers none of them (XSPE_REC_V4 off).
xspe_x86_level(4 "the pinned v4 rec tests'" XSPE_X86_V4 XSPE_REC_V4)
if(XSPE_HOST STREQUAL "x86" AND NOT XSPE_REC_V4)
    message(STATUS "rec_spuvec, rec_spuvecdl, rec_a64_x86 not registered: the building CPU's features (XSPE_X86_FEATURES) lack x86-64-v4's")
endif()
# xspe_x86_bytes(OUT LIST...): LIST, a rec test's files, with the build's x86 selection (XSPE_X86_BUILD) replaced
# by the rec_bytes tests' (XSPE_X86_BYTES)
function(xspe_x86_bytes out)
    string(REPLACE "${XSPE_X86_BUILD}" "${XSPE_X86_BYTES}" r "${ARGN}")
    if(r STREQUAL "${ARGN}")
        message(FATAL_ERROR "xspe_x86_bytes(${out}): the files do not read the build's x86 selection (XSPE_X86_BUILD)")
    endif()
    set(${out} ${r} PARENT_SCOPE)
endfunction()
# The PowerPC's shared tests are the Cell's (the PS3's model, its files without a bus): a build of
# another model or with a machine's bus (the GameCube's gekko, src/sys/gc) runs them on the cell
# files too, and its machine's own list is XSPE_PPC_MACHINE (tests/sys/gc)
set(XSPE_PPC_MACHINE ${XSPE_PPC})
if(NOT XSPE_PPC_MODEL STREQUAL "cell" OR XSPE_PPC_BUS)
    xspe_ppc_files(XSPE_PPC cell OFF)
endif()
# SuperH's shared tests run on all four models without a machine bus; a build with XSPE_SH_BUS
# (Dreamcast, src/sys/dreamcast) keeps its machine's SH list in XSPE_SH_MACHINE
set(XSPE_SH_MACHINE ${XSPE_SH})
if(XSPE_SH_BUS)
    xspe_sh_files(XSPE_SH "sh1;sh2;sh3;sh4" OFF)
endif()
# The x86-64 tiles of that pinned selection, made once per build as the kit's are (cmake/kit.cmake)
# and loaded by the tests that search with them, instead of each test sampling every flag pair again
set(isel_x86_tiles ${CMAKE_CURRENT_BINARY_DIR}/x86tiles.lisp)
set(isel_x86_tiles_in ${XSPE_CORE} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86})
add_custom_command(OUTPUT ${isel_x86_tiles}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${isel_x86_tiles_in}"
        "-DFORM=(dump-host-tiles \"x86\")" -DOUT=${isel_x86_tiles}
        ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${isel_x86_tiles_in} ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
    COMMENT "isel: the x86-64 tiles of the tests' pinned selection"
    VERBATIM)
add_custom_target(isel_x86_tiles ALL DEPENDS ${isel_x86_tiles})
# The PPU -> x86-64 plans of that pinned selection, searched once per build as the kit's are
# (cmake/kit.cmake, in XSPE_CTIL_WORKERS workers too) and loaded by the tests that read them, instead
# of each test searching again; under the PS3's start state (VSCR[NJ] set: src/sys/ps3/start.lisp), as a
# PS3 kit's are
set(isel_ppu_start ${PROJECT_SOURCE_DIR}/src/sys/ps3/start.lisp)
set(isel_ppu_plans ${CMAKE_CURRENT_BINARY_DIR}/ppcx86pl.lisp)
set(isel_ppu_plans_in ${XSPE_CORE} ${isel_ppu_start} ${XSPE_PPC} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${isel_x86_tiles}
    ${XSPE_ISEL_PPCX86})
add_custom_command(OUTPUT ${isel_ppu_plans}
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${isel_ppu_plans_in}"
        "-DFORM=(dump-pair-plans \"ppcx86\")" -DOUT=${isel_ppu_plans}
        -DWORKERS=${XSPE_CTIL_WORKERS} ${xspe_isplans_cache} -P ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
    DEPENDS ctil ${isel_ppu_plans_in} ${PROJECT_SOURCE_DIR}/cmake/isplans.cmake
        ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
    COMMENT "isel: the PPU -> x86-64 plans of the tests' pinned selection"
    VERBATIM)
add_custom_target(isel_ppu_plans ALL DEPENDS ${isel_ppu_plans})
# the tiles' file is another target's output: without this dependency, a parallel build runs its
# command in both targets, and the two write the same file
add_dependencies(isel_ppu_plans isel_x86_tiles)
# ensure tests that read tests/ppcx86pl.lisp succeed even when ctest runs after a scoped build (e.g. ninja ctil)
add_test(NAME isel_ppu_plans_build
    COMMAND ${CMAKE_COMMAND} --build ${CMAKE_BINARY_DIR} --target isel_ppu_plans)
set_tests_properties(isel_ppu_plans_build PROPERTIES
    FIXTURES_SETUP isel_ppu_plans_fix
    PROCESSORS ${XSPE_CTIL_WORKERS})
function(xspe_eval_test name)
    ctil_golden(${name} --eval ${XSPE_GOLDEN_DIR}/${name}.out ${ARGN})
    if(XSPE_ECL_ORACLE)
        add_test(NAME ${name}_ecl
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/${name}_ecl.rsp -DECL=${XSPE_ECL}
                "-DINPUT=${ARGN}" -P ${xspe_tests}/eclcmp.cmake)
        set_tests_properties(${name}_ecl PROPERTIES LABELS oracle)
    endif()
endfunction()
# ctil in Lisp (tools/ctil/src), as the C of the engine ctilcore in ctil (and as Lisp in ECL, the tests _ecl),
# prints each file as btil prints it (tests/ctil/rdcmp.cmake): ctil_read as ctil --read (its heap, reader and
# printer), ctil_eval as ctil --eval (its evaluator)
set(ctil_read_engine ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/package.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/heap.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/ival.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/read.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/rdnum.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/print.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/eval.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/evprim.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/evseq.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/evfmt.lisp)
file(GLOB ctil_read_files ${xspe_tests}/ctil/rd/*.lisp ${xspe_tests}/reader/*.lisp)
file(GLOB ctil_eval_files ${xspe_tests}/ctil/ev/*.lisp)
# a name defined in two files, the files of btil's tests eval_err_*_again and eval_err_*_over_*: one run each
foreach(p macro_again defun_again defvar_again defun_over_macro defmacro_over_defun)
    list(APPEND ctil_eval_files "${xspe_tests}/eval/${p}_a.lisp+${xspe_tests}/eval/${p}_b.lisp")
endforeach()
foreach(t ctil_read ctil_read_ecl ctil_eval ctil_eval_ecl)
    if(t MATCHES "_ecl$" AND NOT XSPE_ECL_ORACLE)
        continue()
    endif()
    set(ecl "")
    if(t MATCHES "_ecl$")
        set(ecl -DECL=${XSPE_ECL})
    endif()
    if(t MATCHES "^ctil_read")
        set(how -DMODE=--read -DLISTVAR=*rd-files* -DDRIVER=${xspe_tests}/ctil/read.lisp)
        set(files "${ctil_read_files}")
    else()
        set(how -DMODE=--eval -DLISTVAR=*ev-files* -DPRELOAD=${xspe_tests}/ctil/read.lisp
            "-DSTART=${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp|${PROJECT_SOURCE_DIR}/tools/ctil/lisp/clsyms.lisp"
            -DDRIVER=${xspe_tests}/ctil/eval.lisp)
        set(files "${ctil_eval_files}")
    endif()
    file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/${t})
    add_test(NAME ${t}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/${t}.rsp ${ecl}
            "-DENGINE=${ctil_read_engine}" "-DFILES=${files}" ${how} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/${t} -P ${xspe_tests}/ctil/rdcmp.cmake)
    set_tests_properties(${t} PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endforeach()
set_tests_properties(ctil_read ctil_eval PROPERTIES LABELS golden)
if(XSPE_ECL_ORACLE)
    set_tests_properties(ctil_read_ecl ctil_eval_ecl PROPERTIES LABELS oracle)
endif()
# ctil in Lisp's 512-bit integers (tools/ctil/src/ival.lisp) against the integers of the Lisp that runs them
xspe_eval_test(ctil_ival ${PROJECT_SOURCE_DIR}/src/core/package.lisp ${PROJECT_SOURCE_DIR}/src/core/types.lisp
    ${PROJECT_SOURCE_DIR}/src/core/host.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/package.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/heap.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/ival.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/read.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/rdnum.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/print.lisp ${PROJECT_SOURCE_DIR}/tools/ctil/src/eval.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/evprim.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/evseq.lisp
    ${PROJECT_SOURCE_DIR}/tools/ctil/src/evfmt.lisp ${xspe_tests}/ctil/ival.lisp)
xspe_eval_test(core_isa ${XSPE_CORE} ${xspe_tests}/core/isa.lisp)
# a variable-length ISA on DEFINSN: a normalised word, units by its encoder (src/core/isa.lisp)
xspe_eval_test(core_isaword ${XSPE_CORE} ${xspe_tests}/core/isaword.lisp)
# an ISA of register writes: the executor that takes its word in parts (DEFINE-EXECUTOR's :parts)
xspe_eval_test(core_isaparts ${XSPE_CORE} ${xspe_tests}/core/isaparts.lisp)
# register files in flat memory (DEFREGS :memory), values below a bound (:below), and SET-REGISTERS
xspe_eval_test(core_regmem ${XSPE_CORE} ${xspe_tests}/core/regmem.lisp)
add_test(NAME core_partstop
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_partstop.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/partstop.lisp)
set_tests_properties(core_partstop PROPERTIES
    PASS_REGULAR_EXPRESSION "vc gone: unsourced: .KEY.: its address alone" FAIL_REGULAR_EXPRESSION "past it")
xspe_eval_test(core_call ${XSPE_CORE} ${xspe_tests}/core/call.lisp)
xspe_eval_test(core_sigmatch ${XSPE_CORE} ${xspe_tests}/core/sigmatch.lisp)
# what a guest's barriers order and the host barriers that cover it (src/core/order.lisp), the PowerPC's own barriers
# stepped in a build whose guest threads run at once (orderbuild.lisp)
xspe_eval_test(core_order ${XSPE_CORE} ${xspe_tests}/core/orderbuild.lisp ${XSPE_PPC} ${xspe_tests}/core/order.lisp)
# a pattern in an ISA's own terms (SIGMATCH-INSNS) refuses a value its field cannot hold (the A64 one: core_sigisa)
add_test(NAME core_sigisa_err
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_sigisa_err.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/sigerr.lisp)
set_tests_properties(core_sigisa_err PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "ld's field rt is 5 bits[;] 32 is no value of it \\(an integer from -16 to 31, _ or %NAME\\)")
# DEFSIGMATCH-ISA refuses an option it does not have, naming it and its options (the :decoder one: core_sigdecode)
add_test(NAME core_sigdecode_err
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_sigdecode_err.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/sigdecerr.lisp)
set_tests_properties(core_sigdecode_err PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "defsigmatch-isa: no option :decode[;] the options: :decoder")
xspe_eval_test(core_hookclob ${XSPE_CORE} ${xspe_tests}/core/hookclob.lisp)
add_test(NAME core_hookclob_none
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_hookclob_none.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/hookclob_none.lisp)
set_tests_properties(core_hookclob_none PROPERTIES
    PASS_REGULAR_EXPRESSION "nes-hook: the ABI :NONE gives no result registers")
# a body that writes what its declaration does not name, or calls a function not defined yet (CHECK-CALL-WRITES)
add_test(NAME core_call_err_mem
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_call_err_mem.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/callerr_mem.lisp)
set_tests_properties(core_call_err_mem PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "DEFCALL BAD-MEM: its body writes the main memory \\(:mem\\), which its declaration does not name \\(it names :channels :write NIL")
add_test(NAME core_call_err_missing
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_call_err_missing.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/callerr_missing.lisp)
set_tests_properties(core_call_err_missing PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "missing required side-effect key :MEMORY")
add_test(NAME core_call_err_order
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_call_err_order.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/callerr_order.lisp)
set_tests_properties(core_call_err_order PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "DEFCALL BAD-ORDER: its writes cannot be read from \\(ECALL5-LATER CPU\\): ECALL5-LATER is not defined yet")
add_test(NAME core_call_err_slot
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_call_err_slot.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/callerr_slot.lisp)
set_tests_properties(core_call_err_slot PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "NONEXISTENT is not a slot of state \\(slots in effect:")
add_test(NAME core_call_err_write
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_call_err_write.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/callerr_write.lisp)
set_tests_properties(core_call_err_write PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "DEFCALL BAD-WRITE: its body writes slot box of ecall3 \\(through ecall3-push\\), which its declaration does not name \\(it names :channels :write \\(CNT\\)")
xspe_eval_test(core_vecmem ${XSPE_CORE} ${xspe_tests}/core/vecmem.lisp)
xspe_eval_test(core_wmem ${XSPE_CORE} ${xspe_tests}/core/wmem.lisp ${xspe_tests}/core/run.lisp)
# two views of the same pages of the flat memory (src/core/mem.lisp, HOST-FMEM-ALIAS): the reference
xspe_eval_test(core_fmalias ${XSPE_CORE} ${xspe_tests}/core/fmalias.lisp ${xspe_tests}/core/run.lisp)
xspe_eval_test(core_aliasedge ${XSPE_CORE} ${xspe_tests}/core/aliasedge.lisp ${xspe_tests}/core/run.lisp)
xspe_eval_test(core_fieldabs ${XSPE_CORE} ${xspe_tests}/core/fieldabs.lisp)
xspe_eval_test(core_covercore ${XSPE_CORE} ${xspe_tests}/core/covercore.lisp)
xspe_eval_test(core_flagbits ${XSPE_CORE} ${xspe_tests}/core/flagbits.lisp)
# the normalized vocabulary (docs/norm.md) on a test ISA, evaluated and lowered
xspe_eval_test(core_norm ${XSPE_CORE} ${xspe_tests}/core/nisa.lisp ${xspe_tests}/core/norm.lisp)
# an instruction no source describes (UNSOURCED, src/core/undef.lisp) stops a run, named, with why: evaluated, and
# lowered (lower_unsourced: the program must fail so)
add_test(NAME core_unsourced
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_unsourced.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE}
        ${xspe_tests}/core/unsisa.lisp ${xspe_tests}/lower/unsourced.lisp ${xspe_tests}/core/unsourced.lisp)
set_tests_properties(core_unsourced PROPERTIES
    PASS_REGULAR_EXPRESSION "prb part: unsourced: .KEY.: what M 1 does is not said" FAIL_REGULAR_EXPRESSION "past it")
# register files that are views of others' bits (DEFREGS :alias, :join), evaluated and lowered (lower_rview)
xspe_eval_test(core_rview ${XSPE_CORE} ${xspe_tests}/core/rview.lisp ${xspe_tests}/core/rviewt.lisp)
# algebraic polynomial normal forms, Diophantine interpolation synthesis, and IEEE 754 float bit-hacks (src/core/dioph.lisp)
xspe_eval_test(core_dioph ${XSPE_CORE} ${xspe_tests}/core/dioph.lisp)
# live core:rules integration of dioph (float bit-hacks, poly/Diophantine) and lperm (shuffle-chain fusion)
xspe_eval_test(core_rules_cas ${XSPE_CORE} ${xspe_tests}/core/rules_cas.lisp)
xspe_eval_test(core_trust ${XSPE_CORE} ${xspe_tests}/core/trust.lisp)
xspe_eval_test(core_float ${XSPE_CORE} ${xspe_tests}/core/float.lisp)
# SEXT with a run-time width (src/core/bits.lisp), evaluated and lowered (lower_sextw)
xspe_eval_test(core_sextw ${XSPE_CORE} ${xspe_tests}/core/sextw.lisp ${xspe_tests}/core/run.lisp)
# LOG of base 10 is C's log10f, not logf(x) / logf(10), evaluated and lowered (lower_logten)
xspe_eval_test(core_logten ${XSPE_CORE} ${xspe_tests}/core/logten.lisp ${xspe_tests}/core/run.lisp)
# FLOAT of an integer past 64 bits rounds once, evaluated and lowered (lower_fltwide)
xspe_eval_test(core_fltwide ${XSPE_CORE} ${xspe_tests}/core/fltwide.lisp ${xspe_tests}/core/run.lisp)
# page tables (src/core/pt.lisp): a toy format in the fine and the sparse form, evaluated and lowered (lower_pt);
# the i486's 32-bit paging as a guest's table in both forms
xspe_eval_test(core_pt ${XSPE_CORE} ${xspe_tests}/core/pt.lisp ${xspe_tests}/core/run.lisp)
xspe_eval_test(core_pt486 ${XSPE_CORE} ${xspe_tests}/core/pt486.lisp ${xspe_tests}/core/run.lisp)
xspe_eval_test(core_pt_sparse_tlb ${XSPE_CORE} ${xspe_tests}/core/pt_sparse_tlb.lisp ${xspe_tests}/core/run.lisp)
# solver-priced bus inline device decode vs window-only fallback (src/core/bus.lisp, src/core/mem.lisp, #1258)
xspe_eval_test(core_bus_inline ${XSPE_CORE}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/costk.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver5.lisp
    ${xspe_tests}/core/bus_inline.lisp)
xspe_eval_test(core_bus_inline_low ${XSPE_CORE} ${xspe_tests}/core/bus_inline_low.lisp ${xspe_tests}/core/run.lisp)
# BC1, BC2 and BC3 blocks decoded, against the Khronos Data Format spec's equations (src/lib/texfmt/bc.lisp)
xspe_eval_test(core_bc ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${xspe_tests}/core/bc.lisp)
# BC4, BC5, BC6H, BC7 and E5B9G9R9 blocks decoded (src/lib/texfmt/bc.lisp), cross-checked against ScarletNX bcn.c
xspe_eval_test(core_bcn ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${xspe_tests}/core/bcn.lisp)
# ASTC LDR blocks decoded across all 14 2D footprints (src/lib/texfmt/astc.lisp), cross-checked against ScarletNX astc.c
xspe_eval_test(core_astc ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/texfmt/astc.lisp ${xspe_tests}/core/astc.lisp)
# ASTC and BC1..BC7 full-block decoders (src/lib/texfmt/{astc,bc}.lisp) parity against per-texel decoders, evaluated and lowered
xspe_eval_test(core_codec_block ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/lib/texfmt/astc.lisp ${xspe_tests}/core/codec_block.lisp ${xspe_tests}/core/run.lisp)
# ETC2 and EAC blocks decoded against Khronos DF 1.3 and ScarletNX etc2_decode.c (src/lib/texfmt/etc.lisp)
xspe_eval_test(core_etc ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/texfmt/etc.lisp ${xspe_tests}/core/etc.lisp)
# the abstract graphics state (src/core/gfx/gfx.lisp): 32 vertex attributes, array/buffer texture kinds and
# subresources, viewport swizzle, conservative rasterization, stream-out, conditional rendering, compute dispatch
xspe_eval_test(core_gfx ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_RTCACHE} ${xspe_tests}/core/gfx.lisp)
xspe_eval_test(core_gfx_gpuown ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/gfx/gpuown.lisp ${xspe_tests}/core/gfx_gpuown.lisp)
# arch-neutral RVSDG core + solver-derived peephole extension hook (src/core/grv*.lisp, #2497)
xspe_eval_test(core_grv_peephole ${XSPE_CORE} ${XSPE_CORE_GRV} ${xspe_tests}/core/grv_peephole.lisp)
# automatic solver decision-tree peephole extraction + grvpass integration (src/core/grvpeep.lisp, #2497)
xspe_eval_test(core_grv_peephole_derive ${XSPE_CORE} ${XSPE_CORE_GRV} ${xspe_tests}/core/grv_peephole_derive.lisp)
# the audio state's rules (src/core/audio/audio.lisp): resampling, the tables, envelopes, effects, events
xspe_eval_test(core_audio ${XSPE_CORE} ${xspe_tests}/core/audio.lisp)
# the resampling rules evaluated and lowered (lower_audrs): the same frames' hashes
xspe_eval_test(core_audrs ${XSPE_CORE} ${xspe_tests}/core/audrs.lisp ${xspe_tests}/core/run.lisp)
# the FM voices (src/core/audio/audfm.lisp): the OPL's ROMs and scripts of register writes, lowered (77000 samples), each
# script's hash [NUKED-OPL3]'s
add_test(NAME lower_audfm
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_audfm.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${xspe_tests}/core/audfm.lisp"
        -DNAME=audfm -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_audfm.out ${xspe_golden_args}
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_audfm PROPERTIES LABELS golden)
# the wavetable voices (src/core/audio/audwt.lisp): gains, pitch, loops, ramps, notes, each by its rule
xspe_eval_test(core_audwt ${XSPE_CORE} ${xspe_tests}/core/audwt.lisp)
if(XSPE_REGEN AND XSPE_SCARLETNX_DIR)
    add_test(NAME core_bcn_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${xspe_tests}/core/bcref.c
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/bcref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/core_bcn.out -P ${xspe_tests}/core/bcref.cmake)
    set_tests_properties(core_bcn_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
    add_test(NAME core_astc_scarletnx
        COMMAND ${CMAKE_COMMAND} ${XSPE_CC_ARG} -DSRC=${xspe_tests}/core/astcref.c
            -DSCARLETNX=${XSPE_SCARLETNX_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/astcref
            -DGOLDEN=${XSPE_GOLDEN_DIR}/core_astc.out -P ${xspe_tests}/core/astcref.cmake)
    set_tests_properties(core_astc_scarletnx PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
endif()
# a texel's canonical value written and read through a format, and the unsigned small floats (src/core/texfmt.lisp)
xspe_eval_test(core_texstore ${XSPE_CORE} ${xspe_tests}/core/texstore.lisp)
# host padding fields ("X", e.g. X8_D24) skipped in TEXFMT-CANDIDATES while depth D -> D still plans (src/core/texfmt.lisp)
xspe_eval_test(core_texfmt_pad ${XSPE_CORE} ${xspe_tests}/core/texfmt_pad.lisp)
# the build's switches as a model (cmake/switch.cmake, docs/design.md "Build switches")
xspe_eval_test(core_build ${XSPE_CORE} ${xspe_tests}/core/build.lisp)
# walks over plans, each shared piece once (src/core/bits.lisp, src/core/dag.lisp): one of 2^60 ways comes to an end
xspe_eval_test(core_planwalk ${XSPE_CORE} ${xspe_tests}/core/planwalk.lisp)
# a device's registers, each declared once (src/core/devreg.lisp): each kind of field, a derived device, each slip's reason
xspe_eval_test(core_devreg ${XSPE_CORE} ${XSPE_CORE_DEVREG} ${xspe_tests}/core/devregbox.lisp ${xspe_tests}/core/devreg.lisp)
list(JOIN XSPE_CORE "|" core_devreg_files)
add_test(NAME core_devregslips COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil>
    "-DFILES=${core_devreg_files}|${XSPE_CORE_DEVREG}|${xspe_tests}/core/devregbox.lisp" -DSLIPS=${xspe_tests}/core/devregslips.lisp
    -DGOLDEN=${xspe_tests}/golden/core_devregslips.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/devregslips
    -P ${xspe_tests}/core/devregslips.cmake)
# the wide guest memory (the switch mem-wide, src/core/mem.lisp): an address past 4 GiB its own, modulo 2^39
xspe_eval_test(core_memwide ${XSPE_CORE} ${xspe_tests}/core/memwmode.lisp ${xspe_tests}/core/memwide.lisp)
# the build's models of its host (cmake/buildmodel.cmake, docs/build-models.md)
xspe_eval_test(core_hostmodel ${XSPE_CORE} ${xspe_tests}/core/hmodel.lisp)
# WORKER-MAP (src/core/worker.lisp) in 3 worker processes (tools/btil/src/worker.c): the results in
# item order with their sharing, the output, and a worker that fails
ctil_golden(core_worker --eval ${XSPE_GOLDEN_DIR}/core_worker.out ${XSPE_CORE} ${xspe_tests}/core/worker.lisp)
ctil_golden(core_workerr --eval ${XSPE_GOLDEN_DIR}/core_workerr.out ${XSPE_CORE} ${xspe_tests}/core/workerr.lisp)
# a function that leaves the map in a worker (a RETURN-FROM to a block outside it): an error with the item
ctil_golden(core_workesc --eval ${XSPE_GOLDEN_DIR}/core_workesc.out ${XSPE_CORE} ${xspe_tests}/core/workesc.lisp)
ctil_golden(core_workone --eval ${XSPE_GOLDEN_DIR}/core_workone.out ${XSPE_CORE} ${xspe_tests}/core/workone.lisp)
xspe_ctil_opts(TESTS core_workone OPTS --workers 2)
# an error that is not the item's (WITH-RUN-ERRORS): it ends the run, with :failed too
ctil_golden(core_workrun --eval ${XSPE_GOLDEN_DIR}/core_workrun.out ${XSPE_CORE} ${xspe_tests}/core/workrun.lisp)
xspe_ctil_opts(TESTS core_workrun OPTS --workers 1)
# a result that does not read back (a struct in it): an error with the item, not a read error in ctil
ctil_golden(core_workunr --eval ${XSPE_GOLDEN_DIR}/core_workunr.out ${XSPE_CORE} ${xspe_tests}/core/workunr.lisp)
xspe_ctil_opts(TESTS core_worker core_workerr core_workesc core_workunr OPTS --workers 3)
# :failed and :limit: an item that fails, or runs past its limit, has a result of its own and the map goes on
# (an item has no limit on Win32: tools/btil/src/worker.c)
if(NOT WIN32)
    ctil_golden(core_workiso --eval ${XSPE_GOLDEN_DIR}/core_workiso.out ${XSPE_CORE} ${xspe_tests}/core/workiso.lisp)
    xspe_ctil_opts(TESTS core_workiso OPTS --workers 3)
endif()
# ctil killed while its workers run: they stop at the item under way, they do not search the rest
if(UNIX)
    # a worker that the system kills: no item's failure
    add_test(NAME core_worksig
        COMMAND sh ${xspe_tests}/core/worksig.sh $<TARGET_FILE:ctil> ${XSPE_CORE} ${xspe_tests}/core/worksig.lisp)
    add_test(NAME core_workkill
        COMMAND sh ${xspe_tests}/core/workkill.sh $<TARGET_FILE:ctil> ${XSPE_CORE} ${xspe_tests}/core/workkill.lisp)
    set_tests_properties(core_workkill PROPERTIES TIMEOUT 120)
elseif(WIN32)
    add_test(NAME core_workkill
        COMMAND powershell -NoProfile -ExecutionPolicy Bypass -File ${xspe_tests}/core/workkill.ps1
            $<TARGET_FILE:ctil> ${XSPE_CORE} ${xspe_tests}/core/workkill.lisp)
    set_tests_properties(core_workkill PROPERTIES TIMEOUT 120)
endif()
set(xspe_cache_models ${XSPE_CORE}
    ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/costk.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver5.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a78c.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp)
xspe_eval_test(core_cache ${xspe_cache_models} ${xspe_tests}/core/cache.lisp)
xspe_eval_test(core_consttab ${xspe_cache_models} ${xspe_tests}/core/consttab.lisp)
xspe_eval_test(core_idiom ${xspe_cache_models} ${xspe_tests}/core/idiom.lisp)
xspe_eval_test(core_loop_cost ${xspe_cache_models} ${xspe_tests}/core/loopcost.lisp)
xspe_eval_test(core_loopres ${XSPE_CORE} ${xspe_tests}/core/loopres.lisp)
xspe_eval_test(core_lperm ${xspe_cache_models} ${xspe_tests}/core/lperm.lisp)
xspe_eval_test(core_portcost ${xspe_cache_models} ${xspe_tests}/core/portcost.lisp)
xspe_eval_test(core_uarch ${xspe_cache_models} ${xspe_tests}/core/uarch.lisp)
xspe_eval_test(core_ucasopt ${xspe_cache_models} ${xspe_tests}/core/ucasopt.lisp)
# the generic CPU cost model (src/core/cost/generic.lisp) and pricing by semantics
xspe_eval_test(core_cost ${XSPE_CORE} ${xspe_tests}/core/cost.lisp)
# the GPU slots of a build of more than one device (src/core/gpuslot.lisp, docs/multigpu.md): the split of a
# dispatch among two AMD GPUs, the CPU and two GPUs, an Intel and an AMD GPU, Metal, the dynamic model and four
# Voodoo2s, priced by the committed models
set(xspe_gpuslot_in ${XSPE_CORE} ${XSPE_VOODOO} ${XSPE_SPIRV}
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/generic.lisp ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/amd/rdna4/navi44.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/amd/rdna2/raphael.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/amd/rdna2/navi22.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/costk.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver5.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/air/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/air/costk.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/air/cost/apple-m5.lisp)
list(REMOVE_DUPLICATES xspe_gpuslot_in)
list(REMOVE_ITEM xspe_gpuslot_in ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/core/contend.lisp)
xspe_eval_test(core_gpuslot ${xspe_gpuslot_in} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp ${xspe_tests}/core/gpuslot.lisp)
xspe_eval_test(core_gpucover ${xspe_gpuslot_in} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp ${xspe_tests}/core/gpucover.lisp)
xspe_eval_test(core_gpudiscover ${xspe_gpuslot_in} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp ${xspe_tests}/core/gpudiscover.lisp)
xspe_eval_test(core_gpucalibrate ${xspe_gpuslot_in} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp ${xspe_tests}/core/gpucalibrate.lisp)
# zero copy as a solver strategy (src/core/gfx/bufplan.lisp): the GS picture's flow on amdgpu, Vulkan (its GPU copy priced
# by navi22's measured fit), sw and Adreno; the bounded check of a ring; BUFPLAN-CASE; the GS's page copies' engines
# by size (span or word, amdgpu, Vulkan, i915), thresholds where measured lines cross, the counters, elision; the
# upload's CPU reads (parameter words shadowed, the row hash dropped) and its memory, amdgpu and i915
xspe_eval_test(core_bufplan ${XSPE_CORE} ${XSPE_SPIRV} ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/amd/rdna2/navi22.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp ${xspe_tests}/core/bufplan.lisp)
# declarative, cost-driven GPU render-pass & barrier DAG planner (src/core/passplan.lisp): hazard DAG,
# non-adjacent pass fusion, prerequisite hoisting, dead clear/fill/write-back DCE, exact barrier set cover,
# cross-architecture TBDR/IMR planning (:vk, :vk-tbdr, :rdna, :adreno) and formal verification
xspe_eval_test(core_passplan ${XSPE_CORE} ${XSPE_VK}
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/adreno/cost.lisp
    ${xspe_tests}/core/passplan.lisp)
# generalized multi-device multiplexing (src/core/passplan.lisp, #2497): weak iGPU + CPU, CPU-to-GPU offload,
# fixed-function Voodoo2 + CPU, TPU v1 + GPU + CPU 3-device pools, and runtime-probed PP-RT-TABLE configuration
xspe_eval_test(core_passplan_hybrid ${XSPE_CORE} ${XSPE_VOODOO} ${XSPE_TPU}
    ${xspe_tests}/core/passplan_hybrid.lisp)
# declarative, cost-driven concurrency, fibering & syncpoint diversification solver (src/core/concplan.lisp +
# src/hostisa/conc.lisp): real hostisa platform/wait/cpu profiles, big.LITTLE placement, 6 sync primitives,
# 3 lock strategies, static/dynamic/hybrid partitioning, and formal verifier
xspe_eval_test(core_concplan ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_CORE_GRV} ${PROJECT_SOURCE_DIR}/src/isel/hostisa.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/cpu.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/unix.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/android.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/android-tensor-g4.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/win32.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/dos.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/wait/io_uring.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/wait/kevent.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/wait/win32.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/wait/ntsync.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/conc.lisp
    ${xspe_tests}/core/concplan.lisp)
# declarative command-stream, syncpoint, stall-prevention & CPU/GPU pair-split multiplexing resolver (src/core/streamplan.lisp)
xspe_eval_test(core_streamplan ${XSPE_CORE} ${xspe_tests}/core/streamplan.lisp)
# zero-allocation Data-Oriented GFX command-stream execution bridge over streamplan.lisp (src/core/gfx/streamexec.lisp)
xspe_eval_test(core_streamexec ${XSPE_CORE} ${xspe_tests}/core/streamexec.lisp)
# what a GPU's accesses need of each other (src/core/gfx/gpusync.lisp), by hand and against the whole history; then the
# barriers passplan gives a plan, read by it
set(xspe_gpusync ${PROJECT_SOURCE_DIR}/src/core/gfx/gpusync.lisp)
xspe_eval_test(core_gpusync ${XSPE_CORE} ${xspe_gpusync} ${xspe_tests}/core/gpusync.lisp)
xspe_eval_test(core_gpusync_plan ${XSPE_CORE} ${xspe_gpusync} ${xspe_tests}/core/gpusync_plan.lisp)
# declarative raw GPU state-shadow, context-roll elimination, draw-batch grouping & fast-clear metadata
# state machine across all six backend profiles (:rdna, :adreno, :i915, :d3dkmt-nvidia, :mali, :rsx)
xspe_eval_test(core_gpustate ${XSPE_CORE} ${xspe_tests}/core/gpustate.lisp)
# the contention models and the scheduler of jobs that share resources (src/core/contend.lisp)
xspe_eval_test(core_contend ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/contend.lisp ${xspe_tests}/core/contend.lisp)
# ... a build of one slot loads none of it (zero cost), and auto on the dynamic build model is CI's (cmake/gpuslots.cmake)
add_test(NAME gpu_multi_zero COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gpumulti0 -P ${xspe_tests}/core/gpumulti0.cmake)
# XSPE_COST_CPU=auto and XSPE_COST_GPU=auto: the model of each CPU core and GPU (cmake/costauto.cmake)
add_test(NAME cost_auto COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DGPUCASES=${xspe_tests}/isa/vk/gpucases.lisp -P ${xspe_tests}/core/costauto.cmake)
# ... and refuses a GPU table it cannot hold to (src/isa/vk/gpus.lisp), the line named
add_test(NAME cost_auto_table COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cost_auto_table -P ${xspe_tests}/core/costtable.cmake)
# universal peripheral-generic hardware cost-probe manifest (tools/cost-manifest.lisp): deterministic JSON across
# CPU, GPU, NPU/DSP, coprocessor, buffer/memory, pass-planner, media, storage/io_uring, window/display, input,
# timer/wait, network, and shared-bus contention registries
set(xspe_cost_manifest_in ${XSPE_CORE}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/bufplan.lisp
    ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spirv/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/spirv/cost/amd/rdna2/navi22.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/ppc/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/ppc/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spu/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/spu/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rsx/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/adreno/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/adreno/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rdna/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/hexagon/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/hexagon/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${PROJECT_SOURCE_DIR}/src/core/grv.lisp ${PROJECT_SOURCE_DIR}/src/isel/hostisa.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/media/ffmpeg.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/wait/io_uring.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/input/evdev.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/window/wayland_raw.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/unix.lisp
    ${PROJECT_SOURCE_DIR}/tools/cost-manifest.lisp
    ${xspe_tests}/core/costmanifest.lisp)
list(REMOVE_DUPLICATES xspe_cost_manifest_in)
add_test(NAME cost_manifest
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/cost_manifest.rsp
        -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/cost_manifest
        "-DINPUT=${xspe_cost_manifest_in}" -P ${xspe_tests}/core/costmanifest.cmake)
set_property(GLOBAL PROPERTY xspe_input_cost_manifest "${xspe_cost_manifest_in}")
# the compilers the configure refuses, and the text it says (cmake/compilercheck.cmake)
add_test(NAME cmake_compiler_check COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -P ${xspe_tests}/core/compilercheck.cmake)
# the processor's clusters from sysfs (cmake/cputopo.cmake): a Pixel-shaped tree, and one with no sysfs
add_test(NAME cmake_cputopo COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -P ${xspe_tests}/core/cputopo.cmake)
# runtime CPU cluster tiering (src/core/cputopo.lisp) and A64 HWCAP feature decoding (src/isa/arm/a64/state.lisp)
xspe_eval_test(core_cputopo_rt ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/sreg.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/state.lisp
    ${xspe_tests}/core/cputopo_rt.lisp)
# C99 runtime probe unit test: A64 AT_HWCAP/AT_HWCAP2 decoder (cpuidrt.h) + sysfs big.LITTLE cluster probe (cputoport.h)
add_executable(core_cputopo_probe ${xspe_tests}/core/cputopo_probe.c)
target_include_directories(core_cputopo_probe PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
if(NOT MSVC)
    target_compile_options(core_cputopo_probe PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
endif()
add_test(NAME core_cputopo_probe COMMAND core_cputopo_probe ${CMAKE_CURRENT_BINARY_DIR}/cputopo_probe_tmp)
set_tests_properties(core_cputopo_probe PROPERTIES TIMEOUT 60)
# the A64 host's model from cmake/hostcpu.cmake: its package, features and C defines, with no x86 cost model
add_test(NAME cmake_hostcpu_a64 COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -P ${xspe_tests}/core/hostcpu.cmake)
# unknown XSPE_HOSTISA_DEVICE values are refused; known overrides (e.g. android + tensor-g4) are loaded (cmake/hostisa.cmake)
add_test(NAME cmake_hostisa_device COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/hostisadev -P ${xspe_tests}/core/hostisa_device.cmake)
# the window's parts the binary gets (SDL 3, the icon), and what the configure says of one left out (cmake/window.cmake)
add_test(NAME cmake_window_check COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -P ${xspe_tests}/core/windowcheck.cmake)
# a build's models of a family (cmake/models.cmake): the old one-model key read as the list's first, a note once;
# a model that is not there refused, naming the ones there
add_test(NAME cmake_models_map COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/modelsmap -P ${xspe_tests}/core/modelsmap.cmake)
# two models of one family (src/core/model.lisp): their own ISAs, MODEL-ISA-OF, WITH-FAMILY-MODELS expanded once each
xspe_eval_test(core_models ${XSPE_CORE} ${xspe_tests}/core/models.lisp)
# what an hle build may weaken, by name; its last line asks for a name nobody declared
xspe_eval_test(core_weaken ${XSPE_CORE} ${xspe_tests}/core/weaken.lisp)
# thread-pool cost lookup keyed by (model, threads) with nearest-thread fallback (src/core/cost/pool.lisp)
xspe_eval_test(core_pool_costs ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/cost/pool.lisp
    ${xspe_tests}/core/pool_costs.lisp)
if(UNIX)
    find_package(Threads REQUIRED)
    add_executable(ctil_pool_fork ${xspe_tests}/ctil/pool_fork.c)
    target_include_directories(ctil_pool_fork PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    target_link_libraries(ctil_pool_fork PRIVATE Threads::Threads)
    if(NOT MSVC)
        target_compile_options(ctil_pool_fork PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    endif()
    add_test(NAME ctil_pool_fork COMMAND ctil_pool_fork)
    set_tests_properties(ctil_pool_fork PROPERTIES TIMEOUT 30)
    add_executable(ctil_pool_outside ${xspe_tests}/ctil/pool_outside.c)
    target_include_directories(ctil_pool_outside PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    target_link_libraries(ctil_pool_outside PRIVATE Threads::Threads)
    if(NOT MSVC)
        target_compile_options(ctil_pool_outside PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    endif()
    add_test(NAME ctil_pool_outside COMMAND ctil_pool_outside)
    set_tests_properties(ctil_pool_outside PROPERTIES TIMEOUT 30 PROCESSORS 4)
    # loops inside loops on that pool: a slot's first use, three deep, more loops than slots, what a thread keeps for its
    # iteration, two hosts' threads, a caller that sleeps; and a trap inside one, on the engines' pool (tools/btil/src/pool.c)
    foreach(t nest trap)
        add_executable(ctil_pool_${t} ${xspe_tests}/ctil/pool_${t}.c)
        target_include_directories(ctil_pool_${t} PRIVATE ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common ${PROJECT_SOURCE_DIR}/tools/btil/src)
        target_link_libraries(ctil_pool_${t} PRIVATE Threads::Threads)
        if(CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
            target_compile_options(ctil_pool_${t} PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
        endif()
        add_test(NAME ctil_pool_${t} COMMAND ctil_pool_${t})
        set_tests_properties(ctil_pool_${t} PROPERTIES TIMEOUT 120 PROCESSORS 4)
    endforeach()
endif()
# the calling conventions (src/core/abi.lisp): every ABI's facts, as the HLEs, the CFI reader and the register map read them
xspe_eval_test(core_abi ${XSPE_CORE} ${xspe_tests}/core/abi.lisp)
# the C++ object model readers (src/core/rtti.lisp) on hand-built Itanium, Arm, PS3 and MSVC images: classes, vtables,
# hierarchy, devirtualisation, the slots a :via :vtable hook rewrites
xspe_eval_test(core_rtti ${XSPE_CORE} ${xspe_tests}/core/rtti.lisp)
# a reader's table capacity past its bound (src/core/rtti.lisp, "Bounds and lookups") is refused at expansion,
# with the value given and the bound
add_test(NAME core_rtti_cap
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_rtti_cap.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/rtti_cap.lisp)
set_tests_properties(core_rtti_cap PROPERTIES
    PASS_REGULAR_EXPRESSION "define-rtti: :vtables 2000000 is outside 1 to 1048576, a reader table's bound")
# thousands of vtables read, each found again by address through the reader's indexes as a walk would find it;
# addresses that are none, and readers of smaller capacities that count what they refused (Itanium and MSVC)
xspe_eval_test(core_rtti_many ${XSPE_CORE} ${xspe_tests}/core/rtti_many.lisp)
add_test(NAME core_rtti_none
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/core_rtti_none.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${xspe_tests}/core/rtti_none.lisp)
set_tests_properties(core_rtti_none PROPERTIES
    PASS_REGULAR_EXPRESSION "ps1-method: :via :vtable, and the ABI :MIPS-O32 gives no C\\+\\+ object model")
# the old XSPE_THREADS in a tree's cache: read as XSPE_THREADS_HOST, a note once (cmake/threads.cmake)
add_test(NAME cmake_threads_map COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/threadsmap -P ${xspe_tests}/core/threadsmap.cmake)
# the old names of renamed keys in a tree's cache: read as the new ones, a note once (cmake/renamed.cmake)
add_test(NAME cmake_renamed_keys COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/renamedkeys -P ${xspe_tests}/core/renamedkeys.cmake)
# tests/sys/gba/same.cmake (the GBA's, DS's and GameCube's interpreted and recompiled runs): a kit not there or a run
# that does not end with 0 fails it, named, even when both runs say the same
add_test(NAME cmake_same_kit COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/samekit -P ${xspe_tests}/sys/gba/samekit.cmake)
# the weak-locks switch: on in hle with host threads, off in mle and lle, ON refused where it cannot be
add_test(NAME cmake_weak_switch COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/weakswitch -P ${xspe_tests}/core/weakswitch.cmake)
# the direct-stack switch: on in hle, off in mle and lle, -DXSPE_DIRECT_STACK overriding either way
add_test(NAME cmake_stack_switch COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/stackswitch -P ${xspe_tests}/core/stackswitch.cmake)
# default XSPE_GPU=auto across platforms, native vs CI/dynamic (cmake/gpudefault.cmake)
add_test(NAME cmake_gpu_default COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gpudefault -P ${xspe_tests}/core/gpudefault.cmake)
# the GPUs XSPE_GPU=nvrm drives, from src/hostisa/nvrm/rm.lisp's DEFNVRM-SM table (cmake/nvrmsm.cmake)
add_test(NAME cmake_nvrm_sm COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -P ${xspe_tests}/core/nvrmsm.cmake)
# default XSPE_*_HOST=auto across platforms, native vs CI/dynamic (cmake/switch.cmake)
add_test(NAME cmake_host_auto COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/hostauto -P ${xspe_tests}/core/hostauto.cmake)
# default XSPE_HOST from CMAKE_SYSTEM_PROCESSOR (cmake/hostdefault.cmake)
add_test(NAME cmake_host_default COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -P ${xspe_tests}/core/hostdefault.cmake)
# XSPE_VK_LIMITS=auto fallback to spec without vulkaninfo; explicit device stays strict (cmake/vklimits.cmake)
add_test(NAME cmake_vklimits_auto COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR}
    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/vklimits_auto -P ${xspe_tests}/core/vklimits_auto.cmake)
# the flags of the C programs that write float reference cases from the host's
# floats (tests/core/fltcases.cmake): strict IEEE semantics
if(CMAKE_C_COMPILER_ID MATCHES "Clang")
    set(xspe_strict_fp -ffp-model=strict)
else()
    set(xspe_strict_fp -frounding-math -fsignaling-nans -ffp-contract=off)
endif()

# The same programs on a big-endian computer (off by default): with XSPE_BE_CC, a C compiler for one and its options,
# each lowered test runs as <name>_be too, compiled by it, run under XSPE_BE_RUN and held to the same golden file.
# tools/besys.sh makes the C library that Clang needs for big-endian PowerPC64:
#   -DXSPE_BE_CC="clang;--target=powerpc64-linux-musl;--sysroot=<besys.sh's OUT>;-mcpu=970;-static;-fuse-ld=lld"
#   -DXSPE_BE_RUN="qemu-ppc64;-cpu;970"
set(XSPE_BE_CC "" CACHE STRING "a C compiler for a big-endian computer, with its options: the lowered tests run there too (*_be)")
set(XSPE_BE_RUN "" CACHE STRING "what runs XSPE_BE_CC's programs here (qemu-ppc64;-cpu;970); empty: this computer does")

# Lowering: ctil --emit, compiled and run with the unix resolute, against
# tests/golden/lower_<name>.out, and against ECL under XSPE_ECL_ORACLE
# (lower_<name>_ecl). xspe_lower_run(test golden-name [NO_ECL] files...) is the
# general form, for tests named otherwise; NO_ECL leaves out the ECL run of a
# program whose output only the unix resolute gives.
# GOLDEN file: the expected output, where it is not the golden directory's <test>.out
# KEEP regex: compare only the golden file's records that match it (goldcmp.cmake), for a build that runs part
# ONLY regex: compare only the program's lines that match it (lowcmp.cmake), for a test of lines of its own
function(xspe_lower_run test name)
    cmake_parse_arguments(PARSE_ARGV 2 run "NO_ECL" "GOLDEN;KEEP;ONLY;PARTS;STDERR_DROP" "ARGS;ECL_ARGS;RUN")
    if(NOT run_GOLDEN)
        set(run_GOLDEN ${XSPE_GOLDEN_DIR}/${test}.out)
    endif()
    set(keep)
    if(run_KEEP)
        set(keep "-DKEEP=${run_KEEP}")
    endif()
    if(run_ONLY)
        list(APPEND keep "-DONLY=${run_ONLY}")
    endif()
    if(run_STDERR_DROP)
        list(APPEND keep "-DSTDERR_DROP=${run_STDERR_DROP}")
    endif()
    if(run_PARTS)
        string(REPLACE ";" "," parts_csv "${run_PARTS}")
        list(APPEND keep "-DPARTS=${parts_csv}")
    endif()
    # RUN: the program that runs the test's (a shell that sets a limit first)
    if(run_RUN)
        string(REPLACE ";" "\\;" runner "-DRUN=${run_RUN}")
        list(APPEND keep "${runner}")
    endif()
    # ARGS: the program's command line, a setting's option among it (--fs-root DIR: src/core/setting.lisp), after
    # the files; ECL_ARGS the oracle's run's, when it differs (a root of its own)
    if(NOT DEFINED run_ECL_ARGS)
        set(run_ECL_ARGS ${run_ARGS})
    endif()
    set(args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower)
    add_test(NAME ${test}
        COMMAND ${CMAKE_COMMAND} ${args} -DCTIL_OPTS=@${xspe_ctil_optdir}/${test}.rsp "-DINPUT=${run_UNPARSED_ARGUMENTS}" -DNAME=${name}
            "-DARGS=${run_ARGS}" -DEXPECTED=${run_GOLDEN} ${keep} ${xspe_golden_args} ${xspe_lowcmp_cache}
            -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(${test} PROPERTIES LABELS golden)
    set_property(GLOBAL PROPERTY xspe_input_${test} "${run_UNPARSED_ARGUMENTS}")
    if(XSPE_ECL_ORACLE AND NOT run_NO_ECL)
        add_test(NAME ${test}_ecl
            COMMAND ${CMAKE_COMMAND} ${args} -DCTIL_OPTS=@${xspe_ctil_optdir}/${test}_ecl.rsp "-DINPUT=${run_UNPARSED_ARGUMENTS}" -DNAME=${name}_ecl -DECL=${XSPE_ECL}
                "-DARGS=${run_ECL_ARGS}" ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
        set_tests_properties(${test}_ecl PROPERTIES LABELS oracle)
    endif()
    if(XSPE_BE_CC)
        string(REPLACE ";" "\\;" be_cc "-DCC=${XSPE_BE_CC};-I${PROJECT_BINARY_DIR}/gen")
        string(REPLACE ";" "\\;" be_run "-DRUN=${XSPE_BE_RUN}")
        add_test(NAME ${test}_be
            COMMAND ${CMAKE_COMMAND} ${args} ${be_cc} ${be_run} -DCTIL_OPTS=@${xspe_ctil_optdir}/${test}_be.rsp "-DINPUT=${run_UNPARSED_ARGUMENTS}" -DNAME=${name}_be
                "-DARGS=${run_ARGS}" -DEXPECTED=${run_GOLDEN} -DGOT=${test}_be -DSRC=${PROJECT_SOURCE_DIR}
                -DBIN=${PROJECT_BINARY_DIR} ${keep} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
        set_tests_properties(${test}_be PROPERTIES LABELS bigendian)
        set_property(GLOBAL APPEND PROPERTY xspe_be_tests ${test})
    endif()
endfunction()
function(xspe_lower_test name)
    xspe_lower_run(lower_${name} ${name} ${ARGN})
endfunction()
# A plan search that tests share (PAIR-SEARCH: the same files read up to it, so the same entry of the build's
# search cache): xspe_search_fixture(fixture TESTS tests... [WORKERS n] [OPTS opts...] INPUT files...) searches
# once a run, in WORKERS (default XSPE_CTIL_WORKERS) workers, as the fixture's setup, which evaluates INPUT (the
# files the tests load up to the search, in their order) and keeps the plans where each test reads them. With no
# cache, each test searches in XSPE_CTIL_WORKERS workers itself. A test whose own files do not start with INPUT
# would search again under another digest, so the configure stops there, the first file that differs named
function(xspe_search_fixture fixture)
    cmake_parse_arguments(PARSE_ARGV 1 fx "" "WORKERS" "TESTS;INPUT;OPTS")
    if(NOT fx_TESTS OR NOT fx_INPUT)
        message(FATAL_ERROR "xspe_search_fixture(${fixture}) needs tests and files: TESTS is '${fx_TESTS}', INPUT is '${fx_INPUT}'")
    endif()
    if(NOT DEFINED fx_WORKERS OR fx_WORKERS STREQUAL "")
        set(fx_WORKERS ${XSPE_CTIL_WORKERS})
    endif()
    list(LENGTH fx_INPUT n)
    foreach(t ${fx_TESTS})
        get_property(in GLOBAL PROPERTY xspe_input_${t})
        if(NOT in)
            message(FATAL_ERROR "xspe_search_fixture(${fixture}): ${t} names no files it evaluates (the global "
                "property xspe_input_${t}, which ctil_golden and xspe_lower_run set)")
        endif()
        list(LENGTH in m)
        set(xspe_fx_match FALSE)
        if(NOT m LESS n)
            list(SUBLIST in 0 ${n} in_prefix)
            if(in_prefix STREQUAL fx_INPUT)
                set(xspe_fx_match TRUE)
            endif()
        endif()
        if(NOT xspe_fx_match)
            set(i 0)
            foreach(f ${fx_INPUT})
                if(i LESS m)
                    list(GET in ${i} g)
                else()
                    set(g "(its files end there)")
                endif()
                if(NOT f STREQUAL g)
                    message(FATAL_ERROR "xspe_search_fixture(${fixture}): ${t} does not read the fixture's files first: "
                        "file ${i} of ${n} is ${f} for the fixture and ${g} for ${t}, so its search is another")
                endif()
                math(EXPR i "${i} + 1")
            endforeach()
        endif()
    endforeach()
    if(xspe_search_cache)
        set(fx_rsp ${CMAKE_CURRENT_BINARY_DIR}/rsp/${fixture}.rsp)
        xspe_write_rsp(${fx_rsp} ${fx_INPUT})
        add_test(NAME ${fixture} COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/${fixture}.rsp --eval ${xspe_ctil_cache_args} @${fx_rsp})
        set_tests_properties(${fixture} PROPERTIES FIXTURES_SETUP ${fixture} PROCESSORS ${fx_WORKERS})
        xspe_ctil_opts(TESTS ${fixture} OPTS --workers ${fx_WORKERS} ${fx_OPTS})
        set_property(TEST ${fx_TESTS} APPEND PROPERTY FIXTURES_REQUIRED ${fixture})
    else()
        foreach(t ${fx_TESTS})
            get_property(seen GLOBAL PROPERTY xspe_search_nocache_${t})
            if(NOT seen)
                set_property(GLOBAL PROPERTY xspe_search_nocache_${t} TRUE)
                set_property(TEST ${t} PROPERTY PROCESSORS ${XSPE_CTIL_WORKERS})
                xspe_ctil_opts(TESTS ${t} OPTS --workers ${XSPE_CTIL_WORKERS})
            endif()
        endforeach()
    endif()
endfunction()

# Lowering rejections: programs ctil must refuse to lower, each with the
# error and exit status it gives (tests/reject/<name>.out).
file(GLOB lower_rejects RELATIVE ${xspe_tests}/reject ${xspe_tests}/reject/*.lisp)
file(MAKE_DIRECTORY ${CMAKE_CURRENT_BINARY_DIR}/reject)
foreach(f ${lower_rejects})
    get_filename_component(t ${f} NAME_WE)
    ctil_golden(reject_${t} "--emit ${CMAKE_CURRENT_BINARY_DIR}/reject/${t}.c"
        ${xspe_tests}/reject/${t}.out ${XSPE_CORE} ${xspe_tests}/reject/${f})
endforeach()

# Each description area adds its own tests in tests/<area>/tests.cmake, using
# xspe_eval_test(name files...) with ${XSPE_CORE} or ${XSPE_LISP} first.
# Every ISA's tests run, whatever role the build gives it (XSPE_ISAS).
# XSPE_ENABLE_TESTING itself (cmake/testing.cmake): a new tree OFF, a tree given ON, a tree from before the option
add_test(NAME cmake_enable_testing COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -DBIN=${CMAKE_CURRENT_BINARY_DIR}/enable_testing -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/enable_testing.cmake)
# the ctil a step of the build runs, native and in a cross build (tools/ctil/host.cmake)
add_test(NAME cmake_host_ctil COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -DBIN=${CMAKE_CURRENT_BINARY_DIR}/host_ctil -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/host_ctil.cmake)
# every machine naming XSPE_MACHINE_REC finds its recompiler pairs onto each CPU host (cmake/recpairs.cmake)
add_test(NAME cmake_rec_pairs COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/rec_pairs.cmake)
# the guest's address space that a build takes, by what the host gives (cmake/guestspace.cmake)
add_test(NAME cmake_guest_space COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/guest_space.cmake)
# the N64's triangles by the GPU: on where the GPU host can, refused by name where it cannot (the switch rdp-grv)
add_test(NAME cmake_rdp_grv COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/rdp_grv.cmake)
# the switches that each input host's name gives (cmake/inputhost.cmake): a rawinput host's window passes the keys on
add_test(NAME cmake_input_hosts COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/input_hosts.cmake)
# each script that tests/ and tools/ run with cmake -P sets its policy version: without one, CMake 3.x runs it with
# the OLD behaviour of each policy (tests/cmake/script_policy.cmake)
add_test(NAME cmake_script_policy COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/script_policy.cmake)
# CTest splits PASS/FAIL/SKIP_REGULAR_EXPRESSION at bare ';' outside [...] (#4252)
add_test(NAME cmake_regex_semicolon COMMAND ${CMAKE_COMMAND} -DROOT=${PROJECT_SOURCE_DIR}
         -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/regex_semicolon.cmake)
set(xspe_test_areas)
foreach(isa ${XSPE_ISAS})
    list(APPEND xspe_test_areas isa/${isa})
endforeach()
# the presenter's tests where the build has it (src/files.cmake); a machine's own tests (tests/sys/<machine>/...)
# check XSPE_MACHINE themselves
if(XSPE_PRESENT)
    set(xspe_present_tests present)
    # backend-neutral async shader/PSO compile job ring (src/core/gfx/progs.lisp)
    xspe_eval_test(core_progs_async ${XSPE_CORE} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${xspe_tests}/core/progs_async.lisp)
else()
    set(xspe_present_tests)
endif()
# the PS3's own (its areas are in the build only when it is the machine)
if(XSPE_MACHINE STREQUAL "ps3")
    set(xspe_ps3_tests sys/ps3/lv2 sys/ps3/loader)
    set(xspe_ps3_late_tests sys/ps3/auto)
else()
    set(xspe_ps3_tests)
    set(xspe_ps3_late_tests)
endif()
# the A64 files of each model (src/isa/arm/a64/files.cmake, XSPE_A64_MODEL): a test names the model it is
# written for, el0 (a Switch program under Horizon's HLE, the x86-64 pair), a78c (a Switch 2 program: the
# features after ARMv8.0) or a57, whichever the build selects
set(XSPE_A64_EL0 ${XSPE_A64})
list(TRANSFORM XSPE_A64_EL0 REPLACE "/model/${XSPE_A64_MODEL}\\.lisp$" "/model/el0.lisp")
set(XSPE_A64_A78C ${XSPE_A64})
list(TRANSFORM XSPE_A64_A78C REPLACE "/model/${XSPE_A64_MODEL}\\.lisp$" "/model/a78c.lisp")
set(XSPE_A64_A57 ${XSPE_A64})
list(TRANSFORM XSPE_A64_A57 REPLACE "/model/${XSPE_A64_MODEL}\\.lisp$" "/model/a57.lisp")
set(XSPE_A64_G4 ${XSPE_A64})
list(TRANSFORM XSPE_A64_G4 REPLACE "/model/${XSPE_A64_MODEL}\\.lisp$" "/model/g4.lisp")
xspe_eval_test(core_round_plan ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp ${xspe_tests}/core/roundplan.lisp)
# native AES-CTR kernels emitted from core:aes-counter-plan (src/isa/{x86,a64}/aesctr.lisp): x86-64 bytes decoded
# end-to-end by x86-decode (:znver4, :skl, :core2 fallback), and A64 kernels executed on xspe's own A64 interpreter
# native SIMD Adler-32 kernels emitted from core:adler-plan (src/core/crypto/adlerplan.lisp +
# src/isa/{x86,a64}/adlerhw.lisp): x86-64 bytes decoded end-to-end by x86-decode (:znver4 512b,
# :skl 256b, :core2 128b) and A64 kernels (:a78c UDOT, :a57 ARMv8.0 widening) executed on A64 interpreter
xspe_eval_test(core_adlerhw ${XSPE_CORE} ${XSPE_LIB} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/adlerhw.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/adlerhw.lisp
    ${xspe_tests}/core/adlerhw.lisp)
# bit-exact against lib:aes-ctr across AES-128/192/256, tails, and 64/128-bit counter wraparound
xspe_eval_test(core_aesctr_hw ${XSPE_CORE} ${XSPE_LIB} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/aesctr.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/aesctr.lisp
    ${xspe_tests}/core/aesctr_hw.lisp)
# native stitched single-pass AES-GCM kernels emitted from core:aes-gcm-plan (src/core/crypto/gcmplan.lisp +
# src/isa/{x86,a64}/aesgcm.lisp): x86-64 bytes decoded end-to-end by x86-decode (:znver4 512-bit ZMM VAES +
# VPCLMULQDQ Karatsuba, :skl 128-bit AES-NI + PCLMULQDQ, :core2 fallback), A64 AESE+AESMC+PMULL kernels
# executed on xspe's own A64 interpreter, and NIST SP 800-38D vectors in ctil --eval
xspe_eval_test(core_aesgcm ${XSPE_CORE} ${XSPE_LIB} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/aesgcm.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/aesgcm.lisp
    ${xspe_tests}/core/aesgcm.lisp)
# native CRC-32 / CRC-32C / GHASH kernels emitted from core:crc-plan / core:ghash-plan
# (src/isa/{x86,a64}/crchw.lisp): x86-64 bytes decoded end-to-end by x86-decode (:znver4 256b,
# :skl 128b, SSE4.2 CRC32C, :core2 fallback) and A64 kernels executed on xspe's A64 interpreter
xspe_eval_test(core_crchw ${XSPE_CORE} ${XSPE_LIB} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/crchw.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/crchw.lisp
    ${xspe_tests}/core/crchw.lisp)
# native SIMD LZ4 & Inflate decompression kernels emitted from core:decomp-plan (src/core/decompplan.lisp +
# src/isa/{x86,a64}/decomphw.lisp): x86-64 bytes decoded end-to-end by x86-decode (:znver4, :skl, :core2, :legacy)
# and A64 kernels (:a78c TBL AdvSIMD) executed live on xspe's A64 interpreter with canary and corrupt checks
xspe_eval_test(core_decomphw ${XSPE_CORE} ${XSPE_LIB} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/decomphw.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/zstdhw.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/decomphw.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/zstdhw.lisp
    ${xspe_tests}/core/decomphw.lisp)
# native SHA-256 and SHA-1 kernels emitted from core:sha256-block-plan / sha1-block-plan
# (src/core/crypto/shaplan.lisp + src/isa/{x86,a64}/shahw.lisp): x86-64 bytes decoded end-to-end by
# x86-decode (:znver4, :skl/:core2 fallback), and A64 kernels executed on xspe's own A64 interpreter
# bit-exact against NIST FIPS 180-4 and :lib across empty, multi-block, and boundary lengths
xspe_eval_test(core_shahw ${XSPE_CORE} ${XSPE_LIB} ${XSPE_X86} ${XSPE_A64_A78C}
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/a57.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/model/g4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/core2.lisp ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/skl.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost/znver4.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/x86/shahw.lisp ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/shahw.lisp
    ${xspe_tests}/core/shahw.lisp)
# the A64 host's kernel files loaded together, as one ctil run makes them all for an A64 host (cmake/hosthw.cmake):
# a name defined in two of them stops that build, and the tests above load each alone
set(core_a64hwset_kernels aesctr crchw aesgcm adlerhw decomphw zstdhw shahw)
list(TRANSFORM core_a64hwset_kernels REPLACE "(.+)" "${PROJECT_SOURCE_DIR}/src/isa/arm/a64/\\1.lisp")
xspe_eval_test(core_a64hwset ${XSPE_CORE} ${XSPE_A64_A78C} ${core_a64hwset_kernels} ${xspe_tests}/core/a64hwset.lisp)
# signature patterns written in the A64 description's terms (src/core/sigmatch.lisp, SIGMATCH-INSNS) over
# llvm-mc's words: the tree's hits equal the naive scan's, each hit decodes as its pattern's instructions
xspe_eval_test(core_sigisa ${XSPE_CORE} ${XSPE_A64_EL0} ${xspe_tests}/core/sigisa.lisp)
# DEFSIGMATCH-ISA's :decoder option: REV with its opc bit free and SHL (vector) with immh free hit REV32's and
# ORR (vector, immediate)'s words without it, their own alone with it (src/core/sigmatch.lisp)
xspe_eval_test(core_sigdecode ${XSPE_CORE} ${XSPE_A64_EL0} ${xspe_tests}/core/sigdecode.lisp)
# the register families and lanes the descriptions' views give (REGS-FAMILY, REGS-LANES): where a 128-bit value
# can live on x86-64 with AVX-512 and on A64, and which register and lane names each place
xspe_eval_test(core_reglanes ${XSPE_CORE} ${XSPE_X86} ${XSPE_A64_EL0} ${xspe_tests}/core/reglanes.lisp)
# DEFINSN :atomic facts and derived atomic-strategy across A64 (v8.0, LSE, LSE2), RV64G and PPC64
xspe_rv64_files(core_atomic_rv64 rv64g)
xspe_eval_test(core_atomic ${XSPE_CORE} ${XSPE_PPC} ${XSPE_A64_A78C} ${core_atomic_rv64} ${xspe_tests}/core/atomic.lisp)
# ABI relocation facts and DEFINSN-derived patchers across A64, RV64, PPC64 and x86-64 ELF tables
xspe_rv64_files(core_reloc_rv64 rv64g)
xspe_eval_test(core_reloc ${XSPE_CORE} ${XSPE_X86} ${XSPE_PPC} ${XSPE_A64_EL0} ${core_reloc_rv64} ${xspe_tests}/core/reloc.lisp)
# parallel-move solver and DEFABI thunk frame planner (src/core/pmove.lisp)
xspe_eval_test(core_pmove ${XSPE_CORE} ${xspe_tests}/core/pmove.lisp)
xspe_eval_test(core_pmove_bad ${XSPE_CORE} ${xspe_tests}/core/pmove_bad.lisp)
# branch odds, model :branch facts, DEFINSN :branch-hint and branch form cost (src/core/branch.lisp)
xspe_eval_test(core_branch ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_A64_EL0}
    ${PROJECT_SOURCE_DIR}/src/isa/ppc/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/spu/cost.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/arm/a64/cost.lisp
    ${xspe_tests}/core/branch.lisp)
# can the compiler build and run a 32-bit i486 program (the lower_*_i486 tests below, rec_vr4300_i486)?
include(CheckCSourceRuns)
set(CMAKE_REQUIRED_FLAGS "-m32 -march=i486")
set(CMAKE_REQUIRED_LINK_OPTIONS -m32)
check_c_source_runs("int main(void) { volatile double x = 1.0; return x * 3.0 == 3.0 ? 0 : 1; }" XSPE_HAVE_I486)
unset(CMAKE_REQUIRED_FLAGS)
unset(CMAKE_REQUIRED_LINK_OPTIONS)
foreach(area
        lib
        audio
        gui
        ${xspe_test_areas}
        ${xspe_present_tests}
        ${xspe_ps3_tests}
        isel
        grv
        rec
        run
        ${xspe_ps3_late_tests}
        dev/audio/ay8910
        dev/audio/djis2
        dev/audio/fm
        dev/audio/gus
        dev/audio/msm6295
        dev/audio/namcowsg
        dev/audio/pokey
        dev/audio/psg
        dev/audio/sb16
        dev/audio/sid
        dev/audio/sn76489
        dev/audio/spu
        dev/audio/spu2
        dev/audio/tiasound
        dev/audio/tms5220
        dev/audio/ym2151
        dev/audio/ym2203
        dev/audio/ym2413
        dev/audio/ym2610
        dev/bus/css
        dev/bus/isa
        dev/bus/pci
        dev/bus/spi
        dev/bus/virtio
        dev/gpu/nvgpu
        dev/input/ps2
        dev/io/i8255
        dev/io/m6522
        dev/io/m6821
        dev/irq/gic
        dev/net/bt
        dev/net/c3705
        dev/net/wlan
        dev/soc/tegra
        dev/storage/ahci
        dev/storage/ata
        dev/storage/blk
        dev/storage/ckd
        dev/storage/nvme
        dev/storage/pflash
        dev/storage/sdhci
        dev/timer/hpet
        dev/timer/rcnt
        dev/usb/core
        dev/usb/ehci
        dev/usb/ohci
        dev/usb/xhci
        dev/video/mc6845
        dev/video/tms9918
        dev/video/vga
        sys/s390
        sys/ps1
        sys/ps2
        sys/n64
        sys/gc
        sys/wii
        sys/wiiu
        sys/a2600
        sys/st
        sys/jaguar
        sys/c64
        sys/amiga
        sys/mac/quadra800
        sys/gb
        sys/gbc
        sys/nes
        sys/md
        sys/neogeo
        sys/msx1
        sys/coleco
        sys/zxspec
        sys/midway8080
        sys/sg1000
        sys/cpc
        sys/apple2
        sys/bbcmicro
        sys/cps1
        sys/williams
        sys/vectrex
        sys/atari800
        sys/coco
        sys/dkong
        sys/odyssey2
        sys/taitof2
        sys/galaxian
        sys/sms
        sys/pacman
        sys/segas16
        sys/mc10
        sys/ti99
        sys/arcadia
        sys/toaplan1
        sys/cave
        sys/dreamcast
        sys/saturn
        sys/threedo
        sys/pce
        sys/pcfx
        sys/vb
        sys/towns
        sys/ngage
        sys/ios
        sys/android/arm64
        sys/zeebo
        sys/nx
        sys/ps4
        sys/ps5
        os/orbis
        sys/ps3
        os/horizon
        sys/ounce
        sys/vita
        sys/nds
        sys/gba
        sys/ctr
        sys/psp
        sys/xbox
        sys/x360
        sys/xone
        sys/xsx
        os/win32
        sys/q35
        sys/subleq
        sys/wasm
        sys/varvara
        sys/cy18
        sys/cy865
        sys/cy180
        sys/cdc1604
        sys/cdc3600
        sys/cdc3300
        sys/cy205
        sys/adsp
        sys/cdsp
        sys/cyber
        amberlith
    )
    if(EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/${area}/tests.cmake)
        include(${CMAKE_CURRENT_SOURCE_DIR}/${area}/tests.cmake)
    endif()
endforeach()
# xcc's tests are on their own line: the list of areas above changes often
include(${CMAKE_CURRENT_SOURCE_DIR}/xcc/tests.cmake)
# the abstract window state's (tests/window), on its own line too
include(${CMAKE_CURRENT_SOURCE_DIR}/window/tests.cmake)
# a kit's host side on a PS3
include(${CMAKE_CURRENT_SOURCE_DIR}/lv2/tests.cmake)
# the media state's and the media formats' (tests/media), on its own line too
include(${CMAKE_CURRENT_SOURCE_DIR}/media/tests.cmake)
# tools/emummc's
include(${CMAKE_CURRENT_SOURCE_DIR}/emummc/tests.cmake)
# the kit's frame wait in each wait host this host builds (tests/hostisa/framewait.c)
include(${CMAKE_CURRENT_SOURCE_DIR}/hostisa/tests.cmake)
# Windows WDDM / D3DKMT hostisa's
include(${CMAKE_CURRENT_SOURCE_DIR}/hostisa/d3dkmt/tests.cmake)
# Shared NVIDIA RM / Linux /dev/nvidia* hostisa's
include(${CMAKE_CURRENT_SOURCE_DIR}/hostisa/nvrm/tests.cmake)
# AMD on Linux (its models are those of tests/isa/rdna)
if(DEFINED XSPE_RDNA_GFX902)
    include(${CMAKE_CURRENT_SOURCE_DIR}/hostisa/amdgpu/tests.cmake)
endif()
# Direct3D 8 hostisa
include(${CMAKE_CURRENT_SOURCE_DIR}/hostisa/d3d8/tests.cmake)
# D3D12 resolute C99 test when src/isa/dx12 is not yet in XSPE_ISAS
if(NOT "dx12" IN_LIST XSPE_ISAS AND EXISTS ${CMAKE_CURRENT_SOURCE_DIR}/isa/dx12/tests.cmake)
    include(${CMAKE_CURRENT_SOURCE_DIR}/isa/dx12/tests.cmake)
endif()
# the skeleton machines stop a build and name their README (docs/machines.md)
include(${CMAKE_CURRENT_SOURCE_DIR}/sys/skeleton.cmake)

# an input a test needs (a disc, a ROM, a suite's checkout): empty leaves the test out and says so,
# missing stops configure naming it (tests/input.cmake)
add_test(NAME cmake_test_input
    COMMAND ${CMAKE_COMMAND} -DSRC=${CMAKE_CURRENT_SOURCE_DIR}/input -DOUT=${CMAKE_CURRENT_BINARY_DIR}/input
        -P ${CMAKE_CURRENT_SOURCE_DIR}/input/check.cmake)
# a file cpmfile.json pins for a build that can go without it (cmake/cpmfile.cmake, the 3DS's, the PS1's and the
# PS3's fonts): fetched and checked, or a warning naming why, and the configure goes on (file:// entries, no network)
add_test(NAME cmake_cpm_file
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/cpmfile
        -P ${CMAKE_CURRENT_SOURCE_DIR}/cpmfile.cmake)
# the PS3's font stand-ins (cmake/ps3.cmake) with one of the four to be had: the configure goes on, a warning for
# each other, and the kit's paths the one file and empty ones (file:// entries, no network)
add_test(NAME cmake_ps3_font
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/ps3font
        -P ${CMAKE_CURRENT_SOURCE_DIR}/ps3font.cmake)
# the 3DS's shared font stand-in (cmake/ctr.cmake) that cannot be had: the configure goes on with a warning, and the
# kit's path to it is empty, so APT refuses the font by name (a file:// entry, no network)
add_test(NAME cmake_ctr_font
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/ctrfont
        -P ${CMAKE_CURRENT_SOURCE_DIR}/ctrfont.cmake)
# cpm_download of a URL with ";" in it, as cpmfile.json's gitweb URLs have (cmake/cpmutil/CPMUtil.cmake)
add_test(NAME cmake_cpm_semicolon
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/cpmsemi
        -P ${CMAKE_CURRENT_SOURCE_DIR}/cpmsemi.cmake)
set_tests_properties(cmake_cpm_semicolon PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
# the 3DS's shared font stand-in as tools/isagen/ctrfont.lisp writes it at build time (cmake/ctr.cmake): a header's
# bytes, a NUL and 0xff among them, and a wrong count refused
add_test(NAME cmake_ctr_fontgen
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/ctrfgen
        -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -P ${CMAKE_CURRENT_SOURCE_DIR}/ctrfgen.cmake)
set_tests_properties(cmake_ctr_fontgen PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
# Horizon's shared font stand-ins (cmake/plfont.cmake) without network or with an empty XSPE_PL_FONT_DIR
add_test(NAME cmake_pl_font
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/plfont
        -P ${CMAKE_CURRENT_SOURCE_DIR}/plfont.cmake)
# cmake/ctr.cmake in two differently named build trees makes identical gen/ctrfont.lisp and lowered C (#816); with
# no run cache (-DRUN_CACHE=OFF), which would give the second tree the first one's C
add_test(NAME cmake_ctr_repro
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DBIN=${CMAKE_CURRENT_BINARY_DIR}/ctrrepro
        -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/cmake_ctr_repro.rsp -DCC=${CMAKE_C_COMPILER} -DGEN=${CMAKE_GENERATOR}
        "-DLISP=${XSPE_CORE};${XSPE_LIB}" -P ${CMAKE_CURRENT_SOURCE_DIR}/ctrrepro.cmake)

xspe_lower_test(basic ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/basic.lisp)
xspe_lower_run(lower_mem_guard mem_guard NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/mem_guard.lisp)
xspe_lower_run(lower_core_gfx_gpuown core_gfx_gpuown ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/gfx/gpuown.lisp ${xspe_tests}/core/gfx_gpuown.lisp)
xspe_lower_run(lower_wmem_guard wmem_guard NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wmem_guard.lisp)
# a large global that is mostly zeros: its values (lower_gzero), and in the C no initialiser for it,
# so that it is in .bss, and its nonzero leaves stored by a constructor (lower_gzero_c)
xspe_lower_test(gzero ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gzero.lisp)
# simple-vector globals: the element type from the value, no declaim needed (lower_gvec)
xspe_lower_test(gvec ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gvec.lisp)
# a place inside a global named by a macro, one array by two names in a loop (lower_gplace); by a second global the
# same is refused (tests/reject/gshare*.lisp)
xspe_lower_test(gplace ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gplace.lisp)
# a trap runs the program's entry on_trap once before its abort; one inside it aborts at once (resolute/unix/unix.c)
if(UNIX)
    xspe_lower_test(ontrap ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ontrap.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/ontrap.c)
endif()
# the run's split of a dispatch among GPU slots (src/core/gpuslot.lisp), in C as in --eval (core_gpuslot)
xspe_lower_test(gsplit ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp ${PROJECT_SOURCE_DIR}/src/core/contend.lisp
    ${PROJECT_SOURCE_DIR}/src/core/gpuslot.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/gsplit.lisp)
# the zero-allocation Data-Oriented heterogeneous DAG evaluator (src/core/passplan.lisp), lowered to C99
xspe_lower_test(passplan ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isa/rdna/package.lisp ${PROJECT_SOURCE_DIR}/src/isa/rdna/cost.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/passplan.lisp)
# runtime-probed multi-device multiplexing in machine-independent lowered C99 (#2497)
xspe_lower_test(passplan_hybrid ${XSPE_CORE} ${XSPE_VOODOO} ${XSPE_TPU}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/passplan_hybrid.lisp)
# zero-allocation Data-Oriented concurrency, fibering & syncpoint diversification runtime (src/core/concplan.lisp), lowered to C99
xspe_lower_test(concplan ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/concplan.lisp)
# live core:concplan wiring inside src/core/sched (build-time spin prices, EWMA syncpoint observation,
# adaptive weak-CAS vs strong-futex lock switching & recovery, M:N hybrid & big.LITTLE cluster placement)
xspe_eval_test(core_sched_bits ${XSPE_CORE} ${XSPE_LIB}
    ${PROJECT_SOURCE_DIR}/src/core/sched/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/table.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hooks.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/conc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/wait.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/run.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/host.lisp
    ${xspe_tests}/core/sched_bits.lisp)
xspe_eval_test(core_sched_wait_buckets ${XSPE_CORE} ${XSPE_LIB}
    ${PROJECT_SOURCE_DIR}/src/core/sched/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/table.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hooks.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/conc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/wait.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/run.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/host.lisp
    ${xspe_tests}/core/sched_wait_buckets.lisp)
xspe_eval_test(core_sched_loop_wait ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp ${XSPE_LIB}
    ${PROJECT_SOURCE_DIR}/src/core/sched/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/table.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hooks.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/conc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/wait.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/run.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/host.lisp
    ${xspe_tests}/core/sched_loop_wait.lisp)
# Windows nt_raw sync/wait hostisa registration & concplan wiring (#3645)
xspe_eval_test(sched_nt_raw ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/core/cputopo.lisp
    ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_CORE_GRV} ${PROJECT_SOURCE_DIR}/src/isel/hostisa.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/cpu.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/platform/win32.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/wait/nt_raw.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/conc.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/sched/nt_raw.lisp)
xspe_lower_test(sched_conc ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/sched/hostntsync.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/sched/spinpriced.lisp ${XSPE_LIB}
    ${PROJECT_SOURCE_DIR}/src/core/sched/package.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hosts.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/table.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/hooks.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/conc.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/wait.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/run.lisp
    ${PROJECT_SOURCE_DIR}/src/core/sched/host.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/sched_conc.lisp)
# zero-allocation Data-Oriented command-stream multiplexing & syncpoint runtime (src/core/streamplan.lisp), lowered to C99
xspe_lower_test(streamplan ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/streamplan.lisp)
# zero-allocation Data-Oriented GFX command-stream execution bridge (src/core/gfx/streamexec.lisp), lowered to C99
xspe_lower_test(streamexec ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/streamexec.lisp)
# live RSX FIFO -> core:stream-exec / core:streamplan bridge (src/isa/rsx/stream.lisp), lowered to C99
xspe_lower_test(rsx_stream ${XSPE_CORE} ${XSPE_RSX} ${CMAKE_CURRENT_SOURCE_DIR}/lower/rsx_stream.lisp)
# the zero-allocation Data-Oriented Cell (:ppu/:spu/:rsx) runtime dispatcher (src/sys/ps3/cellplan.lisp), lowered to C99
xspe_lower_test(cell_dispatch ${XSPE_CORE} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX}
    ${PROJECT_SOURCE_DIR}/src/sys/ps3/cellplan.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/cell_dispatch.lisp)
# the zero-allocation Data-Oriented raw GPU state-shadow & fast-clear metadata state machine (src/core/gfx/gpustate.lisp), lowered to C99
xspe_lower_test(gpustate ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gpustate.lisp)
# the zero-allocation table-driven register-placement chooser (src/core/regplace.lisp), lowered to C99
xspe_lower_test(regplace ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/regplace.lisp)
# keywords as run-time values: compared, stored, specialised on (lower_keyword)
xspe_lower_test(keyword ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/keyword.lisp)
# FLET and LABELS lifted to functions of their own (lower_flet)
xspe_lower_test(flet ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/flet.lisp)
# multiple values: VALUES, MULTIPLE-VALUE-BIND, NTH-VALUE, FLOOR's two (lower_mvalues)
xspe_lower_test(mvalues ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/mvalues.lisp)
# a macro form shared under two sets of local macros expands once under each, so the
# types of the function lowering it settle (lower_mexpand)
xspe_lower_test(mexpand ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/mexpand.lisp)
# SETF, INCF and DECF of a place a MACROLET names expand it in the call site's local macros (lower_setfmenv)
xspe_lower_test(setfmenv ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/setfmenv.lisp)
# a weak section (src/core/lock.lisp): with the weak-locks switch its form runs without the lock, which STRONGLY
# takes where the code needs it; with no build model the section is its ELSE and the caller takes the lock
set(xspe_weak_test ${CMAKE_CURRENT_SOURCE_DIR}/lower/weak.h ${CMAKE_CURRENT_SOURCE_DIR}/lower/weak.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/weak.c)
xspe_lower_test(weak ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/weak-on.lisp ${xspe_weak_test})
xspe_lower_test(weak_off ${XSPE_CORE} ${xspe_weak_test})
# the waits (src/core/wait.lisp): a weak WAIT-FOR starts at the head of its body over work that reads no clock, a
# strong one where it is written, and WAIT-PLAN's choices. No ECL oracle: the reference runs the forms as written
add_test(NAME lower_wait
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_wait.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/wait.h;${CMAKE_CURRENT_SOURCE_DIR}/lower/wait.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/wait.c"
        -DNAME=wait -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_wait.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_wait PROPERTIES LABELS golden)
# a byte loop between a byte array that wraps and guest memory (an SPU's DMA): one copy where the array does not
# wrap, the loop where it does, a byte at a time where guest memory runs past the top; the same sums as the
# reference's loop (lower_memcopy), and the C has the copies (lower_memcopy_c)
xspe_lower_test(memcopy ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/memcopy.lisp)
add_test(NAME lower_memcopy_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_memcopy_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=memcopy_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/memcopy.lisp"
        "-DMATCH=_host_mem_get\\(;_host_mem_put\\(" -P ${xspe_tests}/cmatch.cmake)
# loop unswitching, loop fission for bulk host_mem_get fusion, and 64-bit byte-compare widening
# (loop_unswitch_rewrite, loop_fission_rewrite, loop_widen_rewrite in tools/btil/src/lower.c):
# positive equivalence and negative soundness checks (lower_loopopts), plus C pattern checks (lower_loopopts_c)
xspe_lower_test(loopopts ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/loopopts.lisp)
add_test(NAME lower_loopopts_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_loopopts_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=loopopts_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/loopopts.lisp"
        "-DMATCH=_host_mem_get\\(;_host_mem_put\\(;_be_word64\\(;_host_mem_read64\\("
        -P ${xspe_tests}/cmatch.cmake)
# independent loops (src/core/par.lisp): a tile loop on the resolute's workers, a leaf row loop in lanes, a leaf
# loop alone, a loop of a count that is not a constant (split, or workers where the pool was not measured); the
# sums as ECL's (lower_indep), and in the C the workers' calls and the lanes' pragma (lower_indep_c)
xspe_lower_test(indep ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/indep.lisp)
add_test(NAME lower_indep_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_indep_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=indep_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/indep.lisp"
        "-DMATCH=CTIL_PAR_FOR\\(.*_parfn1, ;CTIL_PAR_FOR\\(f_core__id_split_[0-9]+_parfn1, ;CTIL_LANES$;struct .*_par1 { int8_t p_core__bias; int8_t p_core__scale;"
        -P ${xspe_tests}/cmatch.cmake)
# arithmetic modulo 2^32 in an independent loop is of 32 bits in the C, so that a host without wider lanes has vectors of it:
# each operation on edge values against the ordinary loop's (lower_narrow), and in the C the 32-bit shifts (lower_narrow_c)
xspe_lower_test(narrow ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/narrow.lisp)
add_test(NAME lower_narrow_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_narrow_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=narrow_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/narrow.lisp"
        "-DMATCH=\\(uint32_t\\)\\(.*\\) << \\(;\\(int32_t\\)\\(.*\\) >> \\(;\\(int32_t\\)\\(.*\\) >> 5\\)"
        "-DNOMATCH=CTIL_PAR_FOR\\(f_core__nw_heavy"
        -P ${xspe_tests}/cmatch.cmake)
# independent loops recognised from their accesses (tools/btil/src/recog.inc), with no (declare (independent)): the
# sums as the ordinary loops' (lower_recog; its golden is the program lowered without --recognise), and in the C the
# recognised loops' plans and the hybrid guard of a count, a reduction's parts, none for the dependent loops, and
# what --indep-debug says of each loop: static, hybrid with the bound the search found, the reductions, or dependent
# with the reason (lower_recog_c)
xspe_lower_test(recog ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/recog.lisp)
xspe_ctil_opts(TESTS lower_recog OPTS --recognise)
add_test(NAME lower_recog_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_recog_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=recog_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/recog.lisp"
        "-DMATCH=CTIL_PAR_FOR\\(f_core__rc_gather_[0-9]+_parfn1, ;CTIL_PAR_FOR\\(f_core__rc_chains_[0-9]+_parfn1, ;CTIL_PAR_FOR\\(f_core__rc_reduce_[0-9]+_parfn1, ;v_core__hits_[0-9]+_red\\[CTIL_PAR_WORKER\\(\\)\\];<= \\(uint64_t\\)\\(UINT64_C\\(0x40\\)\\);CTIL_LANES$"
        "-DNOMATCH=rc_sum_[0-9]+_parfn;rc_shift_[0-9]+_parfn;rc_window_[0-9]+_parfn;rc_unreduce_[0-9]+_parfn"
        "-DERRMATCH=RC-ROWS:[0-9]+: independent \\(static\\);RC-GATHER:[0-9]+: independent \\(static\\);RC-CHAINS:[0-9]+: independent \\(hybrid: count <= 64\\);RC-SCRATCH:[0-9]+: independent \\(hybrid: \\(%STRUCT-REF CORE::[*]RCS[*] 'CORE::RCS 0\\) <= 12\\);RC-SUM:[0-9]+: dependent: writes a value every iteration shares;RC-SHIFT:[0-9]+: dependent: two iterations meet at once;RC-WINDOW:[0-9]+: dependent: two iterations meet at once;RC-REDUCE:[0-9]+: independent \\(static; reductions: HITS [+] BITS logior TOP max\\);RC-UNREDUCE:[0-9]+: dependent: assigns a variable of the function around it"
        -P ${xspe_tests}/cmatch.cmake)
xspe_ctil_opts(TESTS lower_recog_c OPTS --recognise --indep-debug)
# shared-state classification gate (tools/btil/src/recog.inc): global commutative reductions (effort counters)
# and pure-function memo tables classified safe with deterministic merge / atomic worker access, while
# unclassified/impure shared writes stay conservatively dependent (lower_recog_gate, lower_recog_gate_c)
xspe_lower_test(recog_gate ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/recog_gate.lisp)
xspe_ctil_opts(TESTS lower_recog_gate OPTS --recognise)
add_test(NAME lower_recog_gate_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_recog_gate_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=recog_gate_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/recog_gate.lisp"
        "-DMATCH=CTIL_PAR_FOR\\(f_core__rcg_effort_[0-9]+_parfn1, ;_gred\\[CTIL_PAR_WORKER\\(\\)\\];CTIL_PAR_FOR\\(f_core__rcg_memo_[0-9]+_parfn1, ;CTIL_PAR_FOR\\(f_core__rcg_memo_when_[0-9]+_parfn1, ;CTIL_MEMO_LOAD\\(;CTIL_MEMO_STORE\\("
        "-DNOMATCH=rcg_bad_memo_i_[0-9]+_parfn;rcg_bad_memo_se_[0-9]+_parfn;rcg_bad_gread_[0-9]+_parfn"
        "-DERRMATCH=RCG-EFFORT:[0-9]+: independent \\(static; reductions:.*[*]RCG-EFFORT[*] [+];RCG-MEMO:[0-9]+: independent \\(static; memos: [*]RCG-MEMO[*]\\);RCG-MEMO-WHEN:[0-9]+: independent \\(static; memos: [*]RCG-MEMO2[*]\\);RCG-BAD-MEMO-I:[0-9]+: dependent:;RCG-BAD-MEMO-SE:[0-9]+: dependent:;RCG-BAD-GREAD:[0-9]+: dependent:"
        -P ${xspe_tests}/cmatch.cmake)
xspe_ctil_opts(TESTS lower_recog_gate_c OPTS --recognise --indep-debug)
# a DEFINE-PAGED function (src/core/host.lisp): its values as ECL's (lower_paged), and in the C the scope that
# the loop that stores nothing opens, not the loop that changes the table (lower_paged_c)
xspe_lower_test(paged ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/paged.lisp)
add_test(NAME lower_paged_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_paged_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=paged_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/paged.lisp"
        "-DMATCH=pgo_core__pg_look = 1.$;->gen = pgg_core__pg_look. pe"
        "-DNOMATCH=pgo_core__pg_look_st = 1"
        -P ${xspe_tests}/cmatch.cmake)
# a kit that loads an engine's file lowers none of the engine (src/core/host.lisp, DEFINE-ENGINE-ENTRY)
add_test(NAME lower_engine_apart
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_engine_apart.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=engine_apart
        "-DINPUT=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/isel/package.lisp;${PROJECT_SOURCE_DIR}/src/isel/egcore.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/engineapart.lisp"
        "-DMATCH=kit_main\\(void\\)"
        "-DNOMATCH=egc_;ctil_engine;EGCORE"
        -P ${xspe_tests}/cmatch.cmake)
# CORE's IEEE primitives that a description's own macro expands to: the host's operations, not the reference's
# integer rounding (tests/lower/fmacro.lisp); the values as the reference's (lower_fmacro), the C's operations
# (lower_fmacro_c)
xspe_lower_test(fmacro ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/fmacro.lisp)
add_test(NAME lower_fmacro_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_fmacro_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=fmacro_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/fmacro.lisp"
        "-DMATCH=_fmul64\\(;_fadd64\\(;_fsub64\\("
        "-DNOMATCH=f_core__ieee_mul_;f_core__ieee_add_;f_core__ieee_sub_"
        -P ${xspe_tests}/cmatch.cmake)
# lane maps over the same operands in one LET*, lowered lane by lane once, the result their bodies share
# bound once in each lane (tests/lower/vmapfuse.lisp): the values as the maps' (lower_vmapfuse), the
# shared binding in the C (lower_vmapfuse_c)
xspe_lower_test(vmapfuse ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/vmapfuse.lisp)
add_test(NAME lower_vmapfuse_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_vmapfuse_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=vmapfuse_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/vmapfuse.lisp"
        "-DMATCH=v_shared_[0-9]+ = "
        -P ${xspe_tests}/cmatch.cmake)
# a host call's value dropped in a LET's last form beside NIL: the call still made (lower_dropeff)
xspe_lower_test(dropeff ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/dropeff.lisp)
# an IF whose branches both leave the code around it (a RETURN, a RETURN-FROM): no void result variable (lower_ifbot)
xspe_lower_test(ifbot ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ifbot.lisp)
# an IF with one branch an endless LOOP left only by RETURN-FROM: the other branch's value kept (lower_loopbot)
xspe_lower_test(loopbot ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/loopbot.lisp)
# a comparison whose answer its own types already settle is folded, which keeps the
# generated C free of the comparisons a compiler sees as always true or false, the constant
# on either side; one at its range's end is emitted as an equality
add_test(NAME lower_fold_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_fold_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=fold_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/fold.lisp"
        "-DMATCH=\\(\\(0\\) \\? \\(\\(uint8_t\\)|\\(\\(1\\) \\? \\(\\(uint8_t\\)"
        "-DNOMATCH=\\(\\(uint64_t\\)\\(t[0-9]+\\) < \\(uint64_t\\)\\(UINT64_C\\(0x0\\)\\)\\);\\(\\(uint64_t\\)\\(t[0-9]+\\) >= \\(uint64_t\\)\\(UINT64_C\\(0x0\\)\\)\\)"
        -P ${xspe_tests}/cmatch.cmake)
xspe_lower_test(fold ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/fold.lisp)
# a call of a function whose body is one constant is that constant, so a test on it lowers its live branch alone: the
# C has none of the texts of the dead ones, and still has the effect of an argument
add_test(NAME lower_constfn_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_constfn_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=constfn_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/constfn.lisp"
        "-DMATCH=f_core__cf_next_[0-9]+\\(\\)" "-DNOMATCH=dead"
        -P ${xspe_tests}/cmatch.cmake)
xspe_lower_test(constfn ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/constfn.lisp)
add_test(NAME lower_gzero_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_gzero_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=gzero_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/gzero.lisp"
        "-DMATCH=^static struct s_core__gz g_core__SgzS\\;$;ctil_globals_init;g_core__SgzS\\.base\\.f_core__id = ;^static uint8_t g_core__Sgz_denseS\\[70000\\] = ;^static struct s_core__z_nest g_core__Sz_empty_vecS\\[8\\] = \\{0\\};$;^static int g_core__Sz_boolS\\[4\\] = \\{1, 1, 0, 0\\};$"
        "-DNOMATCH=^static struct s_core__gz g_core__SgzS = ;^static struct s_core__z_nest g_core__Sz_empty_vecS\\[8\\] = \\{\\{"
        -P ${xspe_tests}/cmatch.cmake)
# a large global filled with one nonzero value: its values as the lowered program reads them (lower_gfill) and as
# the evaluator does (lower_gfill_eval: the same lines), and in the C no initialiser for it, a loop over each run of
# 64 or more equal leaves, single stores for a shorter one, and the 4096 stores counting a loop as one (lower_gfill_c)
xspe_lower_test(gfill ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gfill.lisp)
xspe_eval_test(lower_gfill_eval ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gfill.lisp ${xspe_tests}/core/run.lisp)
add_test(NAME lower_gfill_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_gfill_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=gfill_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/gfill.lisp"
        "-DMATCH=^static uint8_t g_core__Sgf_fillS\\[1048576\\]\\;$;^\tfor \\(size_t i = 0\\; i < 1048576\\; i\\+\\+\\)$;^\t\t\\(g_core__Sgf_fillS\\)\\[i\\] = UINT64_C\\(0xA5\\)\\;$;^\t\t\\(g_core__Sgf_tagsS\\)\\[i\\] = UINT64_C\\(0xFFFFFFFFFFFFFFFF\\)\\;$;^\t\t\\(g_core__Sgf_formS\\)\\[i\\] = INT64_C\\(-1\\)\\;$;^\t\t\\(g_core__Sgf_onS\\)\\[i\\] = 1\\;$;^\t\t\\(g_core__Sgf_halfS\\)\\[i\\] = 0\\.5f\\;$;^\t\t\\(g_core__Sgf_negzS\\)\\[i\\] = -0\\.0\\;$;^\t\tg_core__Sgf_boxS\\.f_core__tab\\[i\\] = UINT64_C\\(0x3\\)\\;$;^static uint16_t g_core__Sgf_runsS\\[70000\\]\\;$;^\tfor \\(size_t i = 5000\\; i < 5064\\; i\\+\\+\\)$;^\t\\(g_core__Sgf_runsS\\)\\[6062\\] = UINT64_C\\(0x77\\)\\;$;^static uint8_t g_core__Sgf_edgeS\\[70000\\]\\;$;^\tfor \\(size_t i = 60000\\; i < 70000\\; i\\+\\+\\)$;^static uint8_t g_core__Sgf_overS\\[70000\\] = "
        "-DNOMATCH=^static uint8_t g_core__Sgf_fillS\\[1048576\\] = ;UINT64_C\\(0xA5\\), ;^\t\\(g_core__Sgf_fillS\\)\\[;^\tfor \\(size_t i = 6000\\; ;^\t\\(g_core__Sgf_runsS\\)\\[(0|1000|1999)\\] = "
        -P ${xspe_tests}/cmatch.cmake)
# the same for a large global given as a string: its bytes as the lowered program reads them (no evaluator twin:
# the evaluator reads characters) and its C (lower_gfillstr_c)
xspe_lower_run(lower_gfillstr gfillstr NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gfillstr.lisp)
add_test(NAME lower_gfillstr_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_gfillstr_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=gfillstr_c
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/gfillstr.lisp"
        "-DMATCH=^static uint8_t g_core__Sgf_textS\\[70000\\]\\;$;^\t\\(g_core__Sgf_textS\\)\\[4\\] = 65\\;$;^\t\\(g_core__Sgf_textS\\)\\[5\\] = 66\\;$;^\tfor \\(size_t i = 6\\; i < 1000\\; i\\+\\+\\)$;^\tfor \\(size_t i = 2000\\; i < 69999\\; i\\+\\+\\)$;^\t\t\\(g_core__Sgf_textS\\)\\[i\\] = 65\\;$;^\t\\(g_core__Sgf_textS\\)\\[69999\\] = 67\\;$"
        "-DNOMATCH=^static uint8_t g_core__Sgf_textS\\[70000\\] = ;^\t\\(g_core__Sgf_textS\\)\\[(6|1000|1999)\\] = "
        -P ${xspe_tests}/cmatch.cmake)
# the same with every heap block the C library hands back filled with a pattern (glibc's
# MALLOC_PERTURB_; the threshold keeps ctil's arena chunks off mmap's zeroed pages): ctil
# reads no record field it did not set
set(perturbed_args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
    -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower)
add_test(NAME lower_basic_perturbed
    COMMAND ${CMAKE_COMMAND} ${perturbed_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_basic_perturbed.rsp "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/basic.lisp"
        -DNAME=basic_perturbed -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_basic.out ${xspe_golden_args}
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_basic_perturbed PROPERTIES LABELS golden
    ENVIRONMENT "MALLOC_PERTURB_=165;MALLOC_MMAP_THRESHOLD_=67108864")
# the same lowered with a collection forced every 5000 and every 100000 allocations: the same C, byte for byte
add_test(NAME lower_gcnames
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_gcnames.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/basic.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/gcnames.lisp"
        "-DSTRESS=5000;100000"
        -P ${xspe_tests}/gcnames.cmake)
xspe_lower_test(toy ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/toy.lisp)
xspe_lower_test(vec ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/vec.lisp)
xspe_lower_test(deepif ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/deepif.lisp)
xspe_lower_test(wmem ${XSPE_CORE} ${xspe_tests}/core/wmem.lisp)
# the same on the unix resolute: a memory with no file behind it, mapped at both places
xspe_lower_test(fmalias ${XSPE_CORE} ${xspe_tests}/core/fmalias.lisp)
xspe_lower_test(aliasedge ${XSPE_CORE} ${xspe_tests}/core/aliasedge.lisp)
# a program with no parse of its own takes the settings' options at its entry (src/core/setting.lisp)
add_test(NAME core_settings
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/core_settings.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/core-settings
        "-DINPUT=${XSPE_CORE};${xspe_tests}/core/settings.lisp" -P ${xspe_tests}/core/settings.cmake)
add_test(NAME lower_softalias
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_softalias.rsp -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        -DTESTS=${xspe_tests} -DLOWCMP=${xspe_tests}/lowcmp.cmake -DGOLDEN=${XSPE_GOLDEN_DIR}
        "-DINPUT_FMALIAS=${XSPE_CORE};${xspe_tests}/core/fmalias.lisp"
        "-DINPUT_ALIASEDGE=${XSPE_CORE};${xspe_tests}/core/aliasedge.lisp"
        -P ${xspe_tests}/core/softalias.cmake)
if(WIN32)
    add_test(NAME win32_placeholder
        COMMAND ${CMAKE_COMMAND} -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            -DTESTS=${xspe_tests} -P ${xspe_tests}/core/win32ph.cmake)
endif()
xspe_lower_test(pt ${XSPE_CORE} ${xspe_tests}/core/pt.lisp)
xspe_lower_test(pt486 ${XSPE_CORE} ${xspe_tests}/core/pt486.lisp)
xspe_lower_test(pt_sparse_tlb ${XSPE_CORE} ${xspe_tests}/core/pt_sparse_tlb.lisp)
xspe_lower_test(pt_sparse_mt ${XSPE_CORE} ${xspe_tests}/core/pt_sparse_mt.lisp ${xspe_tests}/core/pt_sparse_mt.h ${xspe_tests}/core/pt_sparse_mt.c)
xspe_lower_test(bus_inline ${XSPE_CORE} ${xspe_tests}/core/bus_inline_low.lisp)
xspe_lower_test(sextw ${XSPE_CORE} ${xspe_tests}/core/sextw.lisp)
xspe_lower_test(audrs ${XSPE_CORE} ${xspe_tests}/core/audrs.lisp)
xspe_lower_test(codec_block ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/lib/texfmt/bc.lisp ${PROJECT_SOURCE_DIR}/src/lib/texfmt/astc.lisp ${xspe_tests}/core/codec_block.lisp)
xspe_lower_test(logten ${XSPE_CORE} ${xspe_tests}/core/logten.lisp)
xspe_lower_test(fltwide ${XSPE_CORE} ${xspe_tests}/core/fltwide.lisp)
xspe_lower_test(norm ${XSPE_CORE} ${xspe_tests}/core/nisa.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/norm.lisp)
xspe_lower_run(lower_unsourced unsourced NO_ECL ${XSPE_CORE} ${xspe_tests}/core/unsisa.lisp ${xspe_tests}/lower/unsourced.lisp)
set_tests_properties(lower_unsourced PROPERTIES LABELS lower PASS_REGULAR_EXPRESSION "prb part: unsourced: .*undef\\.lisp")
xspe_lower_test(rview ${XSPE_CORE} ${xspe_tests}/core/rview.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/rview.lisp)

# The IEEE primitives against the host's C floats: tests/core/fltdiff.c
# writes random cases in each rounding mode with the host's results and
# flags, checked evaluated (the reference) and lowered (the native C of
# round to nearest even, ctilrt.h's fdir helpers for fadd, fsub, fmul, ffma,
# fdiv and fsqrt in the other modes, the reference otherwise).
set(flt_cases ${CMAKE_CURRENT_BINARY_DIR}/core/fltcases.lisp)
add_test(NAME core_fltdiff_cases
    COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} "-DFLAGS=${XSPE_NATIVE_CFLAGS};${xspe_strict_fp}"
        -DSRC=${xspe_tests}/core/fltdiff.c "-DARGS=200;1" -DOUT=${flt_cases} -P ${xspe_tests}/core/fltcases.cmake)
set_tests_properties(core_fltdiff_cases PROPERTIES FIXTURES_SETUP flt_cases)
xspe_eval_test(core_fltdiff ${XSPE_CORE} ${flt_cases} ${xspe_tests}/core/fltdiff.lisp ${xspe_tests}/core/run.lisp)
xspe_lower_test(fltdiff ${XSPE_CORE} ${flt_cases} ${xspe_tests}/core/fltdiff.lisp)
set_tests_properties(core_fltdiff lower_fltdiff PROPERTIES FIXTURES_REQUIRED flt_cases)
# ctil's directed-rounding lowering of fadd, fsub, fmul, ffma, fdiv and fsqrt against the reference
xspe_lower_test(fltdir ${XSPE_CORE} ${xspe_tests}/core/fltdir.lisp)

# The primitives on the 680x0's extended format (:ext68k, :ext68k/24, :ext68k/53) against GNU MPFR:
# tests/core/extdiff.c writes random cases with MPFR's results and flags, checked evaluated and
# lowered. Skipped where MPFR is not installed.
find_path(XSPE_MPFR_INCLUDE mpfr.h)
find_library(XSPE_MPFR_LIB mpfr)
find_library(XSPE_GMP_LIB gmp)
if(XSPE_MPFR_INCLUDE AND XSPE_MPFR_LIB AND XSPE_GMP_LIB)
    set(ext_cases ${CMAKE_CURRENT_BINARY_DIR}/core/extcases.lisp)
    add_test(NAME core_extdiff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DFLAGS=-I${XSPE_MPFR_INCLUDE}
            "-DLIBS=${XSPE_MPFR_LIB};${XSPE_GMP_LIB}" -DSRC=${xspe_tests}/core/extdiff.c "-DARGS=100;1"
            -DOUT=${ext_cases} -P ${xspe_tests}/core/fltcases.cmake)
    set_tests_properties(core_extdiff_cases PROPERTIES FIXTURES_SETUP ext_cases)
    xspe_eval_test(core_extdiff ${XSPE_CORE} ${ext_cases} ${xspe_tests}/core/extdiff.lisp ${xspe_tests}/core/run.lisp)
    xspe_lower_test(extdiff ${XSPE_CORE} ${ext_cases} ${xspe_tests}/core/extdiff.lisp)
    set_tests_properties(core_extdiff lower_extdiff PROPERTIES FIXTURES_REQUIRED ext_cases)
endif()

# The primitives on :ext144 (the x87's layout with a 128-bit significand, values of the 256-bit class) and
# its rounding to :ext80, :ext80/p53 and :ext80/p24 against GNU MPFR: tests/core/x144diff.c writes the
# cases, checked evaluated and lowered. Skipped where MPFR is not installed.
if(XSPE_MPFR_INCLUDE AND XSPE_MPFR_LIB AND XSPE_GMP_LIB)
    set(x144_cases ${CMAKE_CURRENT_BINARY_DIR}/core/x144cases.lisp)
    add_test(NAME core_x144diff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DFLAGS=-I${XSPE_MPFR_INCLUDE}
            "-DLIBS=${XSPE_MPFR_LIB};${XSPE_GMP_LIB}" -DSRC=${xspe_tests}/core/x144diff.c "-DARGS=40;1"
            -DOUT=${x144_cases} -P ${xspe_tests}/core/fltcases.cmake)
    set_tests_properties(core_x144diff_cases PROPERTIES FIXTURES_SETUP x144_cases)
    xspe_eval_test(core_x144diff ${XSPE_CORE} ${x144_cases} ${xspe_tests}/core/x144diff.lisp ${xspe_tests}/core/run.lisp)
    xspe_lower_test(x144diff ${XSPE_CORE} ${x144_cases} ${xspe_tests}/core/x144diff.lisp)
    set_tests_properties(core_x144diff lower_x144diff PROPERTIES FIXTURES_REQUIRED x144_cases)
    # the elementary functions on :ext144 (src/core/fwide.lisp): each result's distance from MPFR's value
    set(fwide_cases ${CMAKE_CURRENT_BINARY_DIR}/core/fwidecases.lisp)
    add_test(NAME core_fwidediff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DFLAGS=-I${XSPE_MPFR_INCLUDE}
            "-DLIBS=${XSPE_MPFR_LIB};${XSPE_GMP_LIB}" -DSRC=${xspe_tests}/core/fwidediff.c "-DARGS=40;1"
            -DOUT=${fwide_cases} -P ${xspe_tests}/core/fltcases.cmake)
    set_tests_properties(core_fwidediff_cases PROPERTIES FIXTURES_SETUP fwide_cases)
    xspe_eval_test(core_fwidediff ${XSPE_CORE} ${fwide_cases} ${xspe_tests}/core/fwidediff.lisp ${xspe_tests}/core/run.lisp)
    xspe_lower_test(fwidediff ${XSPE_CORE} ${fwide_cases} ${xspe_tests}/core/fwidediff.lisp)
    set_tests_properties(core_fwidediff lower_fwidediff PROPERTIES FIXTURES_REQUIRED fwide_cases)
endif()

# The primitives on the x87's double extended format (:ext80, :ext80/p24, :ext80/p53) against the host's own
# x87 (an x86 host only): tests/core/x80diff.c runs each case through the FPU, checked evaluated and lowered.
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(amd64|AMD64|x86_64|i[3-6]86)$")
    set(x80_cases ${CMAKE_CURRENT_BINARY_DIR}/core/x80cases.lisp)
    add_test(NAME core_x80diff_cases
        COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DSRC=${xspe_tests}/core/x80diff.c "-DARGS=60;1"
            -DOUT=${x80_cases} -P ${xspe_tests}/core/fltcases.cmake)
    set_tests_properties(core_x80diff_cases PROPERTIES FIXTURES_SETUP x80_cases)
    xspe_eval_test(core_x80diff ${XSPE_CORE} ${x80_cases} ${xspe_tests}/core/x80diff.lisp ${xspe_tests}/core/run.lisp)
    xspe_lower_test(x80diff ${XSPE_CORE} ${x80_cases} ${xspe_tests}/core/x80diff.lisp)
    set_tests_properties(core_x80diff lower_x80diff PROPERTIES FIXTURES_REQUIRED x80_cases)
endif()

# One IEEE rounding per operation where the floats are the x87's (ctilrt.h, CTIL_XPREC): the cases that two
# roundings get wrong (tests/lower/x87.lisp), lowered and run here and as a 32-bit i486 program; and the
# programs of lower_fltdir and lower_fltdiff as i486 programs, against their golden files.
xspe_lower_test(x87 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/x87.lisp)
# host-mem-hash: the resolute's word-at-a-time hash against the reference's, every length and alignment,
# and ranges past the top of the memory (tests/lower/memhash.lisp)
xspe_lower_test(memhash ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/memhash.lisp)
if(NOT DEFINED XSPE_HAVE_I486)
    message(FATAL_ERROR "XSPE_HAVE_I486 is not defined: its check (tests/CMakeLists.txt, check_c_source_runs) must run before the i486 tests read it")
endif()
if(XSPE_HAVE_I486)
    string(REPLACE ";" "\\;" xspe_cc_i486 "-DCC=${CMAKE_C_COMPILER};-m32;-march=i486")
    foreach(t x87 fltdir fltdiff)
        if(t STREQUAL "x87")
            set(in "${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/x87.lisp")
        elseif(t STREQUAL "fltdir")
            set(in "${XSPE_CORE};${xspe_tests}/core/fltdir.lisp")
        else()
            set(in "${XSPE_CORE};${flt_cases};${xspe_tests}/core/fltdiff.lisp")
        endif()
        add_test(NAME lower_${t}_i486
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_${t}_i486.rsp -DPREFIX=${XSPE_PREFIX} ${xspe_cc_i486}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${in}" -DNAME=${t}_i486 -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_${t}.out
                ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
        set_tests_properties(lower_${t}_i486 PROPERTIES LABELS golden)
    endforeach()
    set_tests_properties(lower_fltdiff_i486 PROPERTIES FIXTURES_REQUIRED flt_cases)
endif()

# Programs for MS-DOS, run in 86Box (tests/dos/tests.cmake): registered only when 86Box and FreeDOS are given
include(${xspe_tests}/dos/tests.cmake)
# Android (tests/android/tests.cmake): the level bands and host rows in script mode; the back ends built by the NDKs
# of XSPE_TEST_ANDROID_NDKS
include(${xspe_tests}/android/tests.cmake)
# Windows 98 (tests/win32/tests.cmake): the win32 resolute's Windows 98 forms, built by mingw-w64's gcc where it is
include(${xspe_tests}/win32/tests.cmake)

# Guest memory on a 32-bit host (tools/ctil/resolute/unix/unix.h, XSPE_HOST_MEM): the window and the
# regions layouts, built -m32 where the compiler can. The floats are SSE2's here (-msse2 -mfpmath=sse):
# this test is of memory only (the x87's are lower_*_i486 above).
include(CheckCSourceCompiles)
set(CMAKE_REQUIRED_FLAGS "-m32 -msse2 -mfpmath=sse")
set(CMAKE_REQUIRED_LINK_OPTIONS -m32)
check_c_source_compiles("int main(void) { return 0; }" XSPE_HAVE_M32)
unset(CMAKE_REQUIRED_FLAGS)
unset(CMAKE_REQUIRED_LINK_OPTIONS)
if(XSPE_HAVE_M32)
    foreach(c window regions past)
        set(cc ${CMAKE_C_COMPILER} -m32 -msse2 -mfpmath=sse)
        if(c STREQUAL "regions")
            list(APPEND cc -DCTIL_MEM_REGIONS=0x18)
        endif()
        string(REPLACE ";" "\\;" cc "-DCC=${cc}")
        add_test(NAME lower_hostmem_${c}
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_hostmem_${c}.rsp -DPREFIX=${XSPE_PREFIX} ${cc}
                -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
                "-DINPUT=${XSPE_CORE};${xspe_tests}/core/hostmem-${c}.lisp;${xspe_tests}/core/hostmem.lisp"
                -DNAME=hostmem_${c} -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_hostmem_${c}.out ${xspe_golden_args}
                ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
    endforeach()
    # the window's top: the program stops with the offset
    set_tests_properties(lower_hostmem_past PROPERTIES PASS_REGULAR_EXPRESSION "aborted.: kit: guest memory offset")
endif()

# Everything at once (the packages keep the areas apart).
# all.lisp names the PS3's packages, the recompiler's too: not in a build without it (XSPE_MACHINE_INTERP, or a
# CPU host with no PS3 pairs yet)
set(at -1)
if(XSPE_MACHINE STREQUAL "ps3")
    list(FIND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/rec/package.lisp at)
endif()
if(at GREATER_EQUAL 0)
    # the plans right before src/isel/recplans.lisp, which keeps them for the recompiler (cmake/kit.cmake)
    list(FIND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/isel/recplans.lisp at)
    if(at LESS 0)
        message(FATAL_ERROR "tests: no src/isel/recplans.lisp in XSPE_LISP, which has the recompiler")
    endif()
    set(all_lisp ${XSPE_LISP})
    list(INSERT all_lisp ${at} ${isel_ppu_plans})
    xspe_eval_test(all_areas ${all_lisp} ${CMAKE_CURRENT_SOURCE_DIR}/all.lisp)
    set_property(TEST all_areas APPEND PROPERTY FIXTURES_REQUIRED isel_ppu_plans_fix)
elseif(XSPE_MACHINE STREQUAL "ps3")
    message(STATUS "all_areas not registered: its golden expects the recompiler in the build (XSPE_HOST=${XSPE_HOST}, XSPE_MACHINE_INTERP=${XSPE_MACHINE_INTERP})")
endif()
xspe_lower_test(spu ${XSPE_CORE} ${XSPE_SPU} ${CMAKE_CURRENT_SOURCE_DIR}/lower/spu.lisp)
# untouched src/isa/spu/mfc.lisp witness: mfc-line-same widens to 64-bit loads and getllar splits into host_mem_get
add_test(NAME lower_spu_loopopts_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_spu_loopopts_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=spu_loopopts_c
        "-DINPUT=${XSPE_CORE};${XSPE_SPU};${CMAKE_CURRENT_SOURCE_DIR}/lower/spu.lisp"
        "-DMATCH=_be_word64\\(;_host_mem_read64\\(;_host_mem_get\\("
        -P ${xspe_tests}/cmatch.cmake)
# a decoder over one run of encoding bits dispatches once (decode-flat), against the tree it replaces
xspe_lower_test(flatdecode ${XSPE_CORE} ${XSPE_SPU} ${CMAKE_CURRENT_SOURCE_DIR}/lower/flatdecode.lisp)
# every SPU compare stepped from edge and random operands against ctil's evaluator, run while the program is lowered
# (the model with the optional double compares)
xspe_lower_test(spucmp ${XSPE_CORE} ${XSPE_SPU_PXC8I} ${CMAKE_CURRENT_SOURCE_DIR}/lower/spucmp.lisp)
# every SPU instruction that only reads and writes registers, the same way (the model with the most of them)
xspe_lower_test(spuops ${XSPE_CORE} ${XSPE_SPU_PXC8I} ${CMAKE_CURRENT_SOURCE_DIR}/lower/spuops.lisp)
xspe_lower_test(ppu ${XSPE_CORE} ${XSPE_PPC} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ppu.lisp)
xspe_lower_test(rsx ${XSPE_CORE} ${XSPE_RSX} ${CMAKE_CURRENT_SOURCE_DIR}/lower/rsx.lisp)
# untouched src/isa/rsx/nv406e.lisp witness: rsx-display-check unswitches (logbitp 0 w) out of the y loop
add_test(NAME lower_rsx_loopopts_c
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_rsx_loopopts_c.rsp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower -DNAME=rsx_loopopts_c
        "-DINPUT=${XSPE_CORE};${XSPE_RSX};${CMAKE_CURRENT_SOURCE_DIR}/lower/rsx.lisp"
        "-DMATCH=if \\(\\(\\(\\(uint64_t\\)\\(v_rsx__w_[0-9]+\\)\\) >> 0\\) & 1\\);uint32_t v_n_[0-9]+ = \\(\\(uint32_t\\)\\(v_n_[0-9]+\\)\\);"
        -P ${xspe_tests}/cmatch.cmake)
xspe_lower_test(texfmt ${XSPE_CORE} ${XSPE_RSX} ${XSPE_VK_PINNED} ${CMAKE_CURRENT_SOURCE_DIR}/lower/texfmt.lisp)
# a 24-bit depth through a 32-bit float and back, every value (a D32 image for a D24 surface)
xspe_lower_test(depth24 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/depth24.lisp)
xspe_lower_test(bytes ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/bytes.lisp)
# a loop gathering bytes big-endian, wrapping at the array's end, lowered to one load where it does not wrap
# (be_gather_rewrite in tools/btil/src/lower.c), against the same gather unmatched
xspe_lower_test(begather ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/begather.lisp)
# a loop storing bytes big-endian, wrapping at the array's end, lowered to one store where it does not wrap
# (be_scatter_rewrite in tools/btil/src/lower.c), against the same store unmatched
xspe_lower_test(bescatter ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/bescatter.lisp)
xspe_lower_test(case ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/case.lisp)
xspe_lower_test(recurse ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/recurse.lisp)
xspe_lower_test(mutual ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/mutual.lisp)
# on Linux the program's threads wait with a timer slack of 1 ns, not the 50 us a thread has unless set
# (tools/ctil/resolute/unix/unix.c, main)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    xspe_lower_test(timerslack ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/timerslack.h
        ${CMAKE_CURRENT_SOURCE_DIR}/lower/timerslack.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/timerslack.c)
endif()
# define-state's table: the packages' globals and the variables named, less :except's
xspe_lower_test(state ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/state.h ${CMAKE_CURRENT_SOURCE_DIR}/lower/state.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/state.c)
# a save state's open files: named by the guest's path, reopened under the fs root the state is loaded with; a file
# that cannot be is said with both paths; the guest's clock goes on from the saved one; KITSTAT1 to 4 refused
# (a host that cannot tell a page in swap says so of its wide space: FreeBSD)
xspe_lower_test(statefs ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/statefs.h ${CMAKE_CURRENT_SOURCE_DIR}/lower/statefs.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/statefs.c STDERR_DROP "^state: this host does not say which pages of the wide space")
# while a guest's thread runs on a host thread a state is neither saved nor loaded, by name
if(NOT WIN32)
    xspe_lower_test(statethreads ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/statethreads.h
        ${CMAKE_CURRENT_SOURCE_DIR}/lower/statethreads.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/statethreads.c)
endif()
# a save state holds the guest's pages that are in swap; without the process's page map a save is refused by name
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    xspe_lower_test(stateswap ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/stateswap.h
        ${CMAKE_CURRENT_SOURCE_DIR}/lower/stateswap.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/stateswap.c)
endif()
xspe_lower_test(condmod ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/condmod.lisp)
xspe_lower_test(wideand ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wideand.lisp)
# a parameter the function assigns is not specialised on the constant a call passes
xspe_lower_test(assignedparam ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/assignedparam.lisp)
xspe_lower_test(wideconst ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wideconst.lisp)
# 256-bit values of the run time (<prefix>_u256)
xspe_lower_test(wide256 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wide256.lisp)
# 512-bit values of the run time (<prefix>_u512, a zmm register's value)
xspe_lower_test(wide512 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wide512.lisp)
# a field wider than 64 bits reaching past bit 256, against ctil's evaluator (lw_modw's LDB, #763)
xspe_lower_test(wideldb ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wideldb.lisp)
xspe_lower_test(growdpb ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/growdpb.lisp)
xspe_lower_test(wideabs ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/wideabs.lisp)
# the exact product of two values that fit a signed word: one signed widening multiply (<prefix>_mul_s64x64)
xspe_lower_test(muls64 ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/muls64.lisp)
# ASH of negative values by run-time counts; one whose result needs more
# than 128 bits must still trap
xspe_lower_test(ashneg ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ashneg.lisp)
xspe_lower_test(localarr ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/localarr.lisp)
xspe_lower_test(text ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/text.lisp)
# EBCDIC kit execution character set (IBM-1047 on generated C, ASCII guests; tools/ctil/resolute/common/charset.h)
# by the build's compiler, or its own C (not the host layer's) by a gcc where that one has no IBM-1047 (Clang 23 has
# not); with neither they are left out, and the configure step says so
include(CheckCCompilerFlag)
check_c_compiler_flag(-fexec-charset=IBM1047 XSPE_HAVE_EXEC_CHARSET_IBM1047)
set(xspe_ebcdic_cc)
if(XSPE_HAVE_EXEC_CHARSET_IBM1047)
    set(xspe_ebcdic_cc ${XSPE_CC_ARG})
else()
    find_program(XSPE_EBCDIC_GCC NAMES gcc DOC "a gcc for lower_text_ebcdic and lower_ebcdic (-fexec-charset=IBM1047)")
    if(XSPE_EBCDIC_GCC)
        file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/ebcdic_probe.c "char a['A' == (char)0xC1 ? 1 : -1];\n")
        execute_process(COMMAND ${XSPE_EBCDIC_GCC} -fexec-charset=IBM1047 -c ${CMAKE_CURRENT_BINARY_DIR}/ebcdic_probe.c
                -o ${CMAKE_CURRENT_BINARY_DIR}/ebcdic_probe.o
            RESULT_VARIABLE rc OUTPUT_QUIET ERROR_QUIET)
        if(rc EQUAL 0)
            set(xspe_ebcdic_cc ${XSPE_CC_ARG} -DKIT_CC=${XSPE_EBCDIC_GCC})
        endif()
    endif()
    if(NOT xspe_ebcdic_cc)
        message(STATUS "lower_text_ebcdic and lower_ebcdic are left out: neither ${CMAKE_C_COMPILER} nor a gcc here has -fexec-charset=IBM1047")
    endif()
endif()
if(xspe_ebcdic_cc)
    add_test(NAME lower_text_ebcdic
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_text_ebcdic.rsp
            -DPREFIX=${XSPE_PREFIX} ${xspe_ebcdic_cc} -DCHARSET=ebcdic
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/text.lisp"
            -DNAME=text_ebcdic -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_text.out
            ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(lower_text_ebcdic PROPERTIES LABELS golden)
    add_test(NAME lower_ebcdic
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_ebcdic.rsp
            -DPREFIX=${XSPE_PREFIX} ${xspe_ebcdic_cc} -DCHARSET=ebcdic
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${PROJECT_SOURCE_DIR}/src/run/package.lisp;${PROJECT_SOURCE_DIR}/src/run/hosts.lisp;${PROJECT_SOURCE_DIR}/src/run/cli.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/ebcdic_probe.h;${CMAKE_CURRENT_SOURCE_DIR}/lower/ebcdic_probe.c;${CMAKE_CURRENT_SOURCE_DIR}/lower/ebcdic.lisp"
            -DNAME=ebcdic "-DARGS=--probe;hello-ascii" -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_ebcdic.out
            ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(lower_ebcdic PROPERTIES LABELS golden)
endif()
xspe_lower_run(lower_ashovf ashovf ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/ashovf.lisp)
set_tests_properties(lower_ashovf PROPERTIES PASS_REGULAR_EXPRESSION "integer overflow")
# a signed 64-bit quotient that needs 65 bits (-2^63 / -1, the JVM's ldiv) wraps, it does not trap
xspe_lower_test(divovf ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/divovf.lisp)
# rotates by run-time counts lowered as one rotate (lw_rot), against the evaluator and an unmatched form
xspe_lower_test(rotate ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/rotate.lisp)
# host directory entry cache (tools/ctil/resolute/dirent_cache.h, win32.c, unix.c): sorting, nested walks, file sizes, and mutation invalidation
add_test(NAME lower_dirent_cache
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_dirent_cache.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/lower/direntcache.lisp"
        -DNAME=direntcache
        "-DARGS=${CMAKE_CURRENT_BINARY_DIR}/lower/direntfs/dev_hdd0/dc;--fs-root;${CMAKE_CURRENT_BINARY_DIR}/lower/direntfs"
        -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_dirent_cache.out ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_dirent_cache PROPERTIES LABELS golden)
# the PS3 machine's lowered tests (its areas are in the build only when it is the machine)
if(XSPE_MACHINE STREQUAL "ps3")
xspe_lower_test(loader ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${XSPE_LOADER} ${CMAKE_CURRENT_SOURCE_DIR}/lower/loader.lisp)
xspe_lower_test(png ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_SOURCE_DIR}/lower/png.lisp)
# the audio state's mixer in a build whose host keeps the ring itself (audio-store: the ASIO host's, ALSA's, the
# servers'): each period begun and each frame through the host's inline HOST-AUDIO-BEGIN and HOST-AUDIO-STORE
# (lower/audstore.h in place of the resolute's), in its place, in order
xspe_lower_test(audstore ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lib/audstore.lisp ${XSPE_LIB}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/audstore.h
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/audstore.lisp)
# XSPE_AUDIO_HOST=none (:audio-none): writes --audio-out's file when asked, and stays silent without it (#3763)
xspe_lower_run(lower_audnone audnone NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lib/audnone.lisp ${XSPE_LIB}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/audnone.lisp
    ARGS --audio-out ${CMAKE_CURRENT_BINARY_DIR}/lower/audnone.raw ${CMAKE_CURRENT_BINARY_DIR}/lower/audnone.raw)
xspe_lower_run(lower_audnone_off audnone_off NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lib/audnone.lisp ${XSPE_LIB}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/audnone.lisp)
# the HLE's host interfaces in the unix resolute: real files below a sandbox root
xspe_lower_test(hle ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/lower/hle.lisp
    ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/lower/hlefs ECL_ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/lower/hlefs_ecl)
# the firmware's flash in the unix resolute: /dev_flash is the directory --flash names, a dump, read-only, and
# without --flash FS-ROOT/dev_flash; the kit says which is in effect, which the ECL reference does not (NO_ECL)
xspe_lower_run(lower_flash flash NO_ECL ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/flash.lisp
    ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/lower/flashfs --flash ${CMAKE_CURRENT_BINARY_DIR}/lower/flashfs/dev_hdd0/lf)
file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/lower/flashdefaultfs/dev_flash/data/a.txt "a flash file")
xspe_lower_run(lower_flashdefault flashdefault NO_ECL ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/flashdefault.lisp ARGS --fs-root ${CMAKE_CURRENT_BINARY_DIR}/lower/flashdefaultfs)
xspe_lower_test(sched ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/sched.lisp)
# the watchdog's dump on the PS3 for a program built to livelock: each thread's state, wait, pc and last call
xspe_lower_test(stallreport ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/stallreport.lisp)
# the PPU's time base on the deterministic scheduler: the virtual clock's, the same in every run
xspe_lower_test(timebase ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/timebase.lisp)
# a PS3 save state holds the thread machinery: threads saved asleep are back, with the clock, in a new process
xspe_lower_test(statethr ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/statethr.h ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX}
    ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/statethr.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/statethr.c)
# the PS3's time sources together: a sleep never ends before its time by mftb, lv2's clocks keep pace with it
xspe_lower_test(ps3time ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/ps3time.lisp)
# VSYNC flips on the deterministic scheduler: one a vblank, at the vblank's time; a full command buffer waits for the FIFO
xspe_lower_test(flipvsync ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/flipvsync.lisp)
# the time of the files the guest changes on the deterministic scheduler: the guest's date, the same in every run
xspe_lower_test(fstime ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/fstime.lisp)
# the same programs in the host mode (src/core/sched/host.lisp): a host thread for
# each PPU thread. No ECL oracle: the reference has no threads (src/core/sched/hosts.lisp).
add_test(NAME lower_sched_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_sched_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/sputhrprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/schedhost.lisp"
        -DNAME=sched_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_sched_host.out ${xspe_golden_args}
        # W's two SPUs on one watched word: either order, each line by the SPU whose mark it shows
        "-DMEMBERS=^watch: 0004023" -DMEMBERS_COUNT=2
        "-DMEMBERS_OK=by SPU 1 pc [0-9A-F]+: [0-9A-F]+ -> (5A0000)?01$|by SPU 2 pc [0-9A-F]+: [0-9A-F]+ -> (5A0000)?02$"
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_sched_host PROPERTIES LABELS golden TIMEOUT 300)
# the same on host threads in a build that weakens the machine lock (the weak-locks switch, src/core/lock.lisp):
# the uncontended lwmutex calls of program A run without it. The same golden file.
add_test(NAME lower_sched_weak
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_sched_weak.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostweak.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/sputhrprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/schedhost.lisp"
        -DNAME=sched_weak -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_sched_host.out -DGOT=lower_sched_weak.out
        ${xspe_golden_args}
        "-DMEMBERS=^watch: 0004023" -DMEMBERS_COUNT=2
        "-DMEMBERS_OK=by SPU 1 pc [0-9A-F]+: [0-9A-F]+ -> (5A0000)?01$|by SPU 2 pc [0-9A-F]+: [0-9A-F]+ -> (5A0000)?02$"
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_sched_weak PROPERTIES LABELS golden TIMEOUT 300)
# one lwmutex, four threads, four adds a round under it (tests/sys/ps3/lv2/lwmprg.lisp): none lost on the
# deterministic scheduler, on host threads under the machine lock, and on host threads without it for the
# uncontended calls (the weak-locks switch)
set(xspe_lwm_test HOSTFILE;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/lwmprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/lwmutex.lisp)
foreach(v "" host weak)
    set(lwm_inputs ${xspe_lwm_test})
    if(v STREQUAL "")
        list(REMOVE_ITEM lwm_inputs HOSTFILE)
        set(lwm_name lwmutex)
    else()
        if(v STREQUAL "host")
            set(lwm_model hostmode)
        else()
            set(lwm_model hostweak)
        endif()
        list(TRANSFORM lwm_inputs REPLACE "^HOSTFILE$" ${CMAKE_CURRENT_SOURCE_DIR}/sched/${lwm_model}.lisp)
        set(lwm_name lwmutex_${v})
    endif()
    add_test(NAME lower_${lwm_name}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_${lwm_name}.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${XSPE_CORE};${lwm_inputs}" -DNAME=${lwm_name}
            -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_${lwm_name}.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(lower_${lwm_name} PROPERTIES LABELS golden TIMEOUT 300)
endforeach()
# weakened sysPrxForUser calls (spinlock, thread_once, system_time, is_stack, memset/memcpy/strlen;
# tests/sys/ps3/lv2/prxweak.lisp): deterministic, host under the machine lock, and host with :weak-locks
set(xspe_prxweak_test HOSTFILE;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/prxweak.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/prxweak.lisp)
foreach(v "" host weak)
    set(pw_inputs ${xspe_prxweak_test})
    if(v STREQUAL "")
        list(REMOVE_ITEM pw_inputs HOSTFILE)
        set(pw_name prxweak)
    else()
        if(v STREQUAL "host")
            set(pw_model hostmode)
        else()
            set(pw_model hostweak)
        endif()
        list(TRANSFORM pw_inputs REPLACE "^HOSTFILE$" ${CMAKE_CURRENT_SOURCE_DIR}/sched/${pw_model}.lisp)
        set(pw_name prxweak_${v})
    endif()
    add_test(NAME lower_${pw_name}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_${pw_name}.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
            "-DINPUT=${XSPE_CORE};${pw_inputs}" -DNAME=${pw_name}
            -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_${pw_name}.out ${xspe_golden_args}
            ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(lower_${pw_name} PROPERTIES LABELS golden TIMEOUT 300)
endforeach()
# LV2's page faults (tests/sys/ps3/lv2/pgfprg.lisp): a thread at an address with nothing mapped waits, in the host's
# fault handler, until another maps memory there and lets it go on; and the deterministic scheduler's refusal
set(xspe_pgf_test ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/pgfprg.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/pgfault.lisp)
xspe_lower_test(pgfault ${XSPE_CORE} ${xspe_pgf_test})
xspe_lower_run(lower_pgfault_host pgfault_host NO_ECL ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp ${xspe_pgf_test})
set_tests_properties(lower_pgfault_host PROPERTIES TIMEOUT 300)
# a producer and a consumer hand items over under a mutex and a condition variable on host threads, the run in
# short slices whose starts wake every thread (tests/sys/ps3/lv2/condwake.lisp), each timed wait planned as a
# sleep then a spin (tests/sched/spinpriced.lisp): each still sees its own wake at once, not at its deadline
add_test(NAME lower_condwake_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_condwake_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sched/spinpriced.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/condwake.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/condwake.lisp"
        -DNAME=condwake_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_condwake_host.out ${xspe_golden_args}
        "-DSTDERR_DROP=the time-stamp counter runs at [0-9]+ MHz here|a wait priced MWAITX, which this core lacks"
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_condwake_host PROPERTIES LABELS golden TIMEOUT 300)
# an SPU asleep until its reservation is lost wakes at the store that takes it (src/sys/ps3/lv2/spu.lisp,
# line-stored): 2000 sleeps, each ended by a PPU thread's stwcx.
add_test(NAME lower_lr_wake
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_lr_wake.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostweak.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/lrwake.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/lrwake.lisp"
        -DNAME=lr_wake -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_lr_wake.out ${xspe_golden_args}
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_lr_wake PROPERTIES LABELS golden TIMEOUT 300)
# cellAudio on host threads: late, the server runs at once the periods whose block is written, the others half a period apart
add_test(NAME lower_audio_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_audio_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/audiohost.lisp"
        -DNAME=audio_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_audio_host.out ${xspe_golden_args}
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_audio_host PROPERTIES LABELS golden TIMEOUT 300)
# PS3 LV2 vblank ordering against RSX label polling and due sleepers on host threads (#3892, #4201)
add_test(NAME lower_vblankrace_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_vblankrace_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/vblankrace.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/vblankrace.lisp"
        "-DMEMBERS=^(rsx label-64|due sleeper) trials judged "
        "-DMEMBERS_OK=^(rsx label-64|due sleeper) trials judged [0-9A-Fa-f]+$"
        -DMEMBERS_COUNT=2
        -DNAME=vblankrace_host -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_vblankrace_host.out ${xspe_golden_args}
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_vblankrace_host PROPERTIES LABELS golden TIMEOUT 300 SKIP_REGULAR_EXPRESSION "SKIP: ")
# sched-stop-world: a fourth SPU stops the world 50 times while program F runs
add_test(NAME lower_stop_world
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_stop_world.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/stopworld.lisp"
        -DNAME=stop_world -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_stop_world.out ${xspe_golden_args}
        ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
set_tests_properties(lower_stop_world PROPERTIES LABELS golden TIMEOUT 300)
# the watchdog's dump on host threads: said in the run's next turn, the units at work, not parked
add_test(NAME lower_dump_host
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_dump_host.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower/dumphost
        "-DINPUT=${XSPE_CORE};${CMAKE_CURRENT_SOURCE_DIR}/sched/hostmode.lisp;${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/schedprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/casprg.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spucas.lisp;${CMAKE_CURRENT_SOURCE_DIR}/sys/ps3/lv2/spuhost.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/dumphost.lisp"
        -P ${CMAKE_CURRENT_SOURCE_DIR}/sched/dumphost.cmake)
set_tests_properties(lower_dump_host PROPERTIES TIMEOUT 300)
xspe_lower_test(gcm ${XSPE_CORE} ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2} ${CMAKE_CURRENT_SOURCE_DIR}/lower/gcm.lisp)
# cellJpgDec over the media layer on FFmpeg, in a build that has it (cmake/ffmpeg.cmake)
if(TARGET FFmpeg::avcodec)
    set(xspe_lower_media -DCTIL_MEDIA_FFMPEG "-I$<TARGET_PROPERTY:FFmpeg::avutil,INTERFACE_INCLUDE_DIRECTORIES>"
        $<TARGET_FILE:FFmpeg::avcodec> $<TARGET_FILE:FFmpeg::swscale> $<TARGET_FILE:FFmpeg::avutil> -lpthread)
    foreach(l ${CMAKE_DL_LIBS})
        list(APPEND xspe_lower_media -l${l})
    endforeach()
    # as xspe_lower_run's: the compiler's list goes through a variable, unquoted
    set(args -DCTIL=$<TARGET_FILE:ctil> -DPREFIX=${XSPE_PREFIX} "${XSPE_CC_ARG}"
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lower)
    add_test(NAME lower_jpgdec
        COMMAND ${CMAKE_COMMAND} ${args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lower_jpgdec.rsp
            "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_PPC};${XSPE_SPU};${XSPE_RSX};${XSPE_LV2};${CMAKE_CURRENT_SOURCE_DIR}/lower/jpgdata.lisp;${CMAKE_CURRENT_SOURCE_DIR}/lower/jpgdec.lisp"
            "-DMEDIA=${xspe_lower_media}" -DNAME=jpgdec -DEXPECTED=${XSPE_GOLDEN_DIR}/lower_jpgdec.out
            ${xspe_golden_args} ${xspe_lowcmp_cache} -P ${xspe_tests}/lowcmp.cmake)
    set_tests_properties(lower_jpgdec PROPERTIES LABELS golden)
endif()
# cellJpgDec over the pure-Lisp media layer (XSPE_MEDIA_HOST=lisp, zero FFmpeg): exact same golden as FFmpeg
xspe_lower_run(lower_jpgdec_lisp lower_jpgdec ${XSPE_CORE} ${CMAKE_CURRENT_SOURCE_DIR}/lower/medialisp.lisp
    ${XSPE_LIB} ${XSPE_PPC} ${XSPE_SPU} ${XSPE_RSX} ${XSPE_LV2}
    ${CMAKE_CURRENT_SOURCE_DIR}/lower/jpgdata.lisp ${CMAKE_CURRENT_SOURCE_DIR}/lower/jpgdec.lisp)
endif()

# the compiler launcher of cmake/ccache.cmake: a second tree takes the object another tree compiled
if(xspe_ccache AND CMAKE_HOST_UNIX)
    add_test(NAME build_ccache
        COMMAND ${CMAKE_COMMAND} -DCCACHE=${xspe_ccache} "${XSPE_CC_ARG}" -DMODULE=${PROJECT_SOURCE_DIR}/cmake/ccache.cmake
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ccache -P ${xspe_tests}/ccache.cmake)
endif()
# the build's kit.c, made with ctil's run cache (cmake/ctilcache.cmake), against the one ctil gives without
# (-DRUN_CACHE=OFF)
if(xspe_ctil_cache AND kit_c)
    add_test(NAME kit_runcache
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF -DCTIL_OPTS=@${xspe_ctil_optdir}/kit_runcache.rsp -DKIT=${kit_c} -DWORKERS=${XSPE_CTIL_WORKERS}
            "-DARGS=-R;${xspe_resolutes};--prefix;${XSPE_PREFIX};@${kit_rsp}"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/kitcache -P ${xspe_tests}/kitcache.cmake)
endif()

# the host's network and --deterministic: refused, with why, before the image is read (src/run/machine.lisp; the
# network state's host backend, src/lib/nethost.lisp)
if(TARGET ${XSPE_PREFIX} AND XSPE_NET_HOST_ON)
    add_test(NAME net_refuse COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --no-gpu --deterministic --net host image)
    add_test(NAME net_refuse_lan COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --no-gpu --deterministic --net lan image)
    set_tests_properties(net_refuse PROPERTIES PASS_REGULAR_EXPRESSION
        "^kit: --net host with --deterministic: the host's network is not deterministic [(]loop or off is[)][;] kit --help lists the options\n$")
    set_tests_properties(net_refuse_lan PROPERTIES PASS_REGULAR_EXPRESSION
        "^kit: --net lan with --deterministic: the host's network is not deterministic [(]loop or off is[)][;] kit --help lists the options\n$")
endif()

# a big-endian run (<name>_be) needs what its test needs and passes as it does: properties set after the test was added
get_property(xspe_be_tests GLOBAL PROPERTY xspe_be_tests)
foreach(t IN LISTS xspe_be_tests)
    foreach(p PASS_REGULAR_EXPRESSION FIXTURES_REQUIRED TIMEOUT)
        get_test_property(${t} ${p} v)
        if(v)
            set_tests_properties(${t}_be PROPERTIES ${p} "${v}")
        endif()
    endforeach()
endforeach()

# each test's ctil options (xspe_ctil_opts, above): the build's, then STOKE's chains pinned (8, whatever the build's
# are: isel_stokepin checks it), then the test's own, one response file a test
get_property(xspe_all_tests DIRECTORY PROPERTY TESTS)
file(READ ${xspe_ctil_rsp} xspe_ctil_rsp_build)
string(APPEND xspe_ctil_rsp_build "--set \"isel-stoke-chains=8\"\n")
foreach(t IN LISTS xspe_all_tests)
    get_property(o GLOBAL PROPERTY xspe_ctil_opts_${t})
    string(REPLACE ";" " " o "${o}")
    file(CONFIGURE OUTPUT ${xspe_ctil_optdir}/${t}.rsp CONTENT "${xspe_ctil_rsp_build}${o}\n")
endforeach()

# CLAUDE.md and .claude/ in ASD-STE100 (.claude/skills/ste100), the checker's own
# test, and the command guard's cases (.claude/hooks/guard.py)
find_package(Python3 COMPONENTS Interpreter QUIET)
if(Python3_Interpreter_FOUND)
    add_test(NAME claude_ste100 COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/.claude/skills/ste100/check.py --all)
    add_test(NAME claude_ste100_checker COMMAND sh ${PROJECT_SOURCE_DIR}/.claude/skills/ste100/test/test-check.sh)
    add_test(NAME claude_guard COMMAND sh ${PROJECT_SOURCE_DIR}/.claude/hooks/test-guard.sh)
    # the CI's choice of machines and heavy tests for a change (tools/ci/suite-set.py), on fixed trees
    # ctil's static containers against the largest program that Windows starts, on every host
    if(TARGET ctil)
        add_test(NAME ctil_image_size COMMAND ${Python3_EXECUTABLE} ${xspe_tests}/ctil/imagesize.py $<TARGET_FILE:ctil> ${CMAKE_NM})
    endif()
    add_test(NAME ci_suite_set COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-suite-set.py)
    # the tests a commit range reaches in a configured tree (tools/ci/affected-tests.py), on a throwaway project
    # configured with this build's CMake, and its Ninja where the build has one
    if(CMAKE_GENERATOR MATCHES "Ninja")
        set(xspe_ci_ninja ${CMAKE_MAKE_PROGRAM})
    else()
        set(xspe_ci_ninja)
    endif()
    add_test(NAME ci_affected_tests COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-affected-tests.py
        ${CMAKE_COMMAND} ${xspe_ci_ninja})
    # a ctest run that names no tests stops before any test runs (tools/ci/ctest-scope.py, cmake/ctestscope.cmake):
    # the command lines, then a throwaway project run by this build's ctest
    add_test(NAME ci_ctest_scope COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-ctest-scope.py
        ${CMAKE_COMMAND} ${CMAKE_CTEST_COMMAND})
    # one command that builds and runs the tests a selection names and no others (tools/ci/run-tests.py), on a
    # throwaway project with this build's CMake and Ninja
    if(xspe_ci_ninja)
        add_test(NAME ci_run_tests COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-run-tests.py
            ${CMAKE_COMMAND} ${xspe_ci_ninja})
    endif()
    # the documentation held to the checkout (tools/ci/check-docs.py): each option and setting the binary's
    # declarations have is in docs/run.md and back, the modes, links, indexes; then the check itself on small
    # trees; then the build's own binary, each option and setting its --help lists
    add_test(NAME docs_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-docs.py)
    add_test(NAME ci_check_docs COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-docs.py)
    # the sys/ boundary guard (tools/ci/check-sys.py): keeps GPU/CPU host backend specifics out of src/sys/
    add_test(NAME sys_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-sys.py)
    add_test(NAME ci_check_sys COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-sys.py)
    # each weakening of src/ has its section in docs/relaxations.md, and the page names no other
    add_test(NAME weakenings_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-weakenings.py)
    add_test(NAME ci_check_weakenings COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-weakenings.py)
    # the M x N pairing ban guard (tools/ci/check-pairings.py): bans new bespoke guest/host pairing files
    add_test(NAME pairings_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-pairings.py)
    add_test(NAME ci_check_pairings COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-pairings.py)
    # the core/ and present/ boundary guard (tools/ci/check-arch-boundary.py): no ISA package in src/core/, no
    # machine in src/present/, one GPU host's ISAs a presenter
    add_test(NAME arch_boundary_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-arch-boundary.py)
    add_test(NAME ci_check_arch_boundary COMMAND ${Python3_EXECUTABLE}
        ${PROJECT_SOURCE_DIR}/tools/ci/test-check-arch-boundary.py)
    # fast static placement gate (tools/ci/check-placement.py): src/core/ arch-neutrality, thin-only host-isel
    # ceilings, and arch-free defun placement; then the check itself on synthetic trees and diffs
    add_test(NAME placement_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-placement.py)
    add_test(NAME ci_check_placement COMMAND ${Python3_EXECUTABLE}
        ${PROJECT_SOURCE_DIR}/tools/ci/test-check-placement.py)
    # 1-level + 2-level src/sys/ discovery, short aliases, and src/os/ layout tests
    add_test(NAME ci_sys_layout COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-sys-layout.py
        ${CMAKE_COMMAND})
    # no read of an environment variable in xspe's own code but the platform's (tools/ci/check-getenv.py, CLAUDE.md
    # "No getenv"): the tree against the reads still to remove (tools/ci/getenv-left.txt), and the check on small trees
    add_test(NAME getenv_ban COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-getenv.py ${PROJECT_SOURCE_DIR})
    add_test(NAME ci_check_getenv COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-getenv.py)
    # the one-sided plan golden files (tools/ci/goldplan.py, tests/goldcmp.cmake): fake golden pairs, cheaper and
    # gained passing, dearer and lost failing, through goldplan.py and through goldcmp.cmake in cmake -P
    add_test(NAME ci_goldplan COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-goldplan.py
        ${CMAKE_COMMAND})
    # each host tile builder reads its instruction through TILE-WRITES, the always-trap guard (src/isel/host.lisp;
    # tools/ci/check-tile-writes.py): no call of guest-writes :traps in src/ outside it but the guest readers it
    # lists; then the check itself on small trees
    add_test(NAME tile_writes_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-tile-writes.py
        ${PROJECT_SOURCE_DIR})
    add_test(NAME ci_check_tile_writes COMMAND ${Python3_EXECUTABLE}
        ${PROJECT_SOURCE_DIR}/tools/ci/test-check-tile-writes.py)
    # generated x86/i386 DEFINSN bit-range guard (tools/ci/check-x86-gen.py): catches Intel SDM slice typos
    # such as (byte 1 207192) or writes past operand width; then the check itself on small trees
    add_test(NAME x86_gen_byte_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-x86-gen.py
        ${PROJECT_SOURCE_DIR})
    add_test(NAME ci_check_x86_gen COMMAND ${Python3_EXECUTABLE}
        ${PROJECT_SOURCE_DIR}/tools/ci/test-check-x86-gen.py)
    # light multi-machine ctil syntax/macro/type/lowering check (tools/ci/check-machines.py):
    # reuses this build's ctil binary across representative machine/GPU combinations (no extra build trees,
    # no C compilation) to catch invalid runtime types (e.g. i64) and missing packages across machines; a case a
    # recompiler pair with a few of its plans; and first every Lisp file through ctil's reader (check-reads.py).
    # Then each check on what it must refuse
    if(TARGET ctil AND (CMAKE_HOST_UNIX OR CMAKE_HOST_WIN32))
        set(_cm_cache_args)
        if(xspe_ctil_cache)
            set(_cm_cache_args --cache ${xspe_ctil_cache} --cache-max ${XSPE_CTIL_CACHE_MAX})
        endif()
        add_test(NAME ci_check_machines COMMAND ${Python3_EXECUTABLE}
            ${PROJECT_SOURCE_DIR}/tools/ci/check-machines.py
            --ctil $<TARGET_FILE:ctil> --cmake ${CMAKE_COMMAND}
            --work-dir ${PROJECT_BINARY_DIR}/check-machines
            --jobs ${XSPE_CTIL_WORKERS} ${_cm_cache_args})
        add_test(NAME ci_check_machines_selftest COMMAND ${Python3_EXECUTABLE}
            ${PROJECT_SOURCE_DIR}/tools/ci/test-check-machines.py $<TARGET_FILE:ctil>)
        add_test(NAME ci_check_reads_selftest COMMAND ${Python3_EXECUTABLE}
            ${PROJECT_SOURCE_DIR}/tools/ci/test-check-reads.py $<TARGET_FILE:ctil>)
        add_test(NAME ci_check_recompilers_selftest COMMAND ${Python3_EXECUTABLE}
            ${PROJECT_SOURCE_DIR}/tools/ci/test-check-recompilers.py $<TARGET_FILE:ctil>)
        set_tests_properties(ci_check_recompilers_selftest PROPERTIES PROCESSORS 4)
        # a kit's C from two commits, compared without the places of its forms (tools/ci/kit-c-compare.py)
        add_test(NAME ci_kit_c_compare COMMAND ${Python3_EXECUTABLE}
            ${PROJECT_SOURCE_DIR}/tools/ci/test-kit-c-compare.py $<TARGET_FILE:ctil>)
    endif()
    # ctil's run cache held to runs without it (tools/ci/cache-verify.py, ctil --cache-verify): a few runs of this
    # build's ctil that the cache keeps, run again with nothing taken from a cache; then the check itself on a
    # throwaway cache, with a false green made by hand
    if(TARGET ctil AND (CMAKE_HOST_UNIX OR CMAKE_HOST_WIN32))
        if(xspe_ctil_cache)
            add_test(NAME ci_cache_verify COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/cache-verify.py
                --ctil $<TARGET_FILE:ctil> --cache ${xspe_ctil_cache})
        endif()
        add_test(NAME ci_cache_verify_selftest COMMAND ${Python3_EXECUTABLE}
            ${PROJECT_SOURCE_DIR}/tools/ci/test-cache-verify.py $<TARGET_FILE:ctil>)
    endif()
    # every test that runs ctil keeps its runs in ctil's run cache and compiles through the build's launcher
    # (tools/ci/check-ctil-cache.py, tests/caches.cmake): this build's tests as its ctest lists them, when the build
    # has a run cache; and the check on small listings
    if(xspe_ctil_cache)
        add_test(NAME ci_ctil_cache COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-ctil-cache.py
            --ctest ${CMAKE_CTEST_COMMAND} --build ${PROJECT_BINARY_DIR})
    endif()
    add_test(NAME ci_check_ctil_cache COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-ctil-cache.py)
    # shared cross-platform C99 atomic on-disk blob cache (tools/ctil/resolute/common/blobcache.h)
    add_test(NAME resolute_blobcache COMMAND ${Python3_EXECUTABLE} ${xspe_tests}/resolute/blobcache_test.py
        --cc ${CMAKE_C_COMPILER})
    # pull request sign-off contract checker (tools/ci/check-pr-contract.py, .github/PULL_REQUEST_TEMPLATE.md)
    add_test(NAME ci_check_pr_contract COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-pr-contract.py)
    # one implementation of a host function in a kit, a layer's Lisp or a resolute's C (tools/ci/check-hosts.py)
    add_test(NAME hosts_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-hosts.py)
    add_test(NAME ci_check_hosts COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/test-check-hosts.py)
    # src/hostisa/ boundary guard (tools/ci/check-hostisa-boundary.py): no duplicate guest API command descriptions
    add_test(NAME hostisa_boundary_check COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-hostisa-boundary.py)
    add_test(NAME ci_check_hostisa_boundary COMMAND ${Python3_EXECUTABLE}
        ${PROJECT_SOURCE_DIR}/tools/ci/test-check-hostisa-boundary.py)
    # one-command host cost measurement driver (tools/measure-host.py: --dry-run, flag/parser/summary unit tests)
    add_test(NAME measure_host_dryrun COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/test-measure-host.py)
    # M x N guest/host ISA pairing validation sweep driver (tools/isa-sweep.py: discovery, filtering, parser, resume)
    add_test(NAME isa_sweep_unit COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/test-isa-sweep.py)
    # cross-console/cross-GPU profiling CLI tools (tools/prof/: analyze_stats, profile_run, debug_inspect)
    add_test(NAME tools_prof COMMAND ${Python3_EXECUTABLE} -m unittest discover
        -s ${PROJECT_SOURCE_DIR}/tests/tools -p "test_prof_*.py")
    set_tests_properties(tools_prof PROPERTIES LABELS tools)
    # tools/vkcost's scripts: aggregate.py joins runs of one case set, device and driver and refuses the rest;
    # fit.py and summarize.py take a partial run
    add_test(NAME vkcost_scripts COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/vkcost/test_scripts.py)
    # the x86 forms a program's code uses that src/isa/x86 leaves unread (tools/x86use), on an object this build's
    # compiler makes of a function with one such form, disassembled by objdump (GNU's or LLVM's)
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(amd64|AMD64|x86_64)$")
        find_program(XSPE_OBJDUMP NAMES objdump llvm-objdump)
        if(XSPE_OBJDUMP)
            add_test(NAME x86use_unread COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/x86use/test-unread-forms-used.py
                ${CMAKE_C_COMPILER} ${XSPE_OBJDUMP})
        else()
            message(STATUS "x86use_unread not registered: no objdump or llvm-objdump on the PATH (${XSPE_OBJDUMP})")
        endif()
    endif()
    if(TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
        add_test(NAME kit_help_docs COMMAND ${Python3_EXECUTABLE} ${PROJECT_SOURCE_DIR}/tools/ci/check-docs.py
            --kit $<TARGET_FILE:${XSPE_PREFIX}> --machine ${XSPE_MACHINE})
    endif()
endif()
# the committed gen files against a fresh run of their generators in tools/isagen (-DXSPE_REGEN=ON)
if(COMMAND xspe_isagen_tests)
    xspe_isagen_tests()
endif()
