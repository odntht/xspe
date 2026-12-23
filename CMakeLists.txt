# SPDX-License-Identifier: GPL-3.0-or-later
cmake_minimum_required(VERSION 3.28)
# tools/xcc as -DCMAKE_C_COMPILER: CMake knows it by its --version (cmake/xccid.cmake)
include(cmake/xccid.cmake)
project(xspe LANGUAGES C)
if(APPLE)
    enable_language(OBJC)
endif()

if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    # ctil evaluates the whole description at build time: build it optimised
    set(CMAKE_BUILD_TYPE RelWithDebInfo CACHE STRING "Build type" FORCE)
endif()

set(CMAKE_C_STANDARD 99)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

include(cmake/compilercheck.cmake)
option(XSPE_ALLOW_LLVM22 "Build with Clang 22 despite its AVX-512 vector shift miscompile (cmake/compilercheck.cmake)" OFF)
xspe_compiler_check(xspe_cc_error xspe_cc_warning "${CMAKE_C_COMPILER_ID}" "${CMAKE_C_COMPILER_VERSION}"
                    "${CMAKE_C_COMPILER}" "${XSPE_ALLOW_LLVM22}")
if(xspe_cc_error)
    message(FATAL_ERROR "${xspe_cc_error}")
elseif(xspe_cc_warning)
    message(WARNING "${xspe_cc_warning}")
endif()

# the compiler through ccache when it is installed (XSPE_CCACHE), before the first target
include(cmake/ccache.cmake)
xspe_ccache_setup()

include(cmake/testing.cmake)
xspe_testing_setup()
include(cmake/deps.cmake)
# the Opus decoder's conformance inputs, with XSPE_OPUS_VECTORS (RFC 6716's text, RFC 8251's vectors)
include(cmake/opus.cmake)

# what the build knows of its host: native (probed here), a baseline or dynamic, per family
# (XSPE_BUILD_MODEL, XSPE_CPU_MODEL, XSPE_GPU_MODEL, XSPE_WINDOW_MODEL; docs/build-models.md)
include(cmake/buildmodel.cmake)
# A build is made for the system that builds it (README, docs/design.md): every C target, and
# the C the tests and scripts compile from generated code, use the host CPU's full ISA (or the
# level XSPE_CPU_MODEL names).
set(XSPE_NATIVE_CFLAGS -march=native -mtune=native CACHE STRING "C flags for the building system's CPU")
include(CheckCCompilerFlag)
list(JOIN XSPE_NATIVE_CFLAGS " " xspe_native)
check_c_compiler_flag("${xspe_native}" XSPE_NATIVE_CFLAGS_OK)
if(NOT XSPE_NATIVE_CFLAGS_OK)
    message(FATAL_ERROR "${CMAKE_C_COMPILER} does not take XSPE_NATIVE_CFLAGS (${xspe_native})")
endif()
add_compile_options(${XSPE_NATIVE_CFLAGS})
# IEEE float operations stay one rounding each: never contracted into fused multiply-adds, which
# the native ISA has (docs/float.md); the tests' own compiles of generated C say it too
add_compile_options(-ffp-contract=off)

# the C prefix of the code ctil emits (ctil --prefix; tests/prefix.cmake)
set(XSPE_PREFIX kit CACHE STRING "the C prefix of the generated code and the resolutes")
# the worker processes of ctil's plan searches in the build's own steps (ctil --workers, docs/ctil.md);
# 1 searches in ctil alone. By default one for each logical thread, and at most one for each 1 GiB of
# memory: a worker of the AArch32/AArch64 search uses ~450-800 MiB
cmake_host_system_information(RESULT xspe_cores QUERY NUMBER_OF_LOGICAL_CORES)
cmake_host_system_information(RESULT xspe_mem_mib QUERY TOTAL_PHYSICAL_MEMORY)
# CMake has no memory query on FreeBSD (it answers 0, which left every search on one worker): hw.physmem there
if(xspe_mem_mib EQUAL 0 AND CMAKE_HOST_SYSTEM_NAME STREQUAL "FreeBSD")
    execute_process(COMMAND sysctl -n hw.physmem OUTPUT_VARIABLE xspe_physmem OUTPUT_STRIP_TRAILING_WHITESPACE
                    RESULT_VARIABLE xspe_sysctl_rc)
    if(xspe_sysctl_rc EQUAL 0 AND xspe_physmem MATCHES "^[0-9]+$")
        math(EXPR xspe_mem_mib "${xspe_physmem} / 1048576")
    endif()
endif()
math(EXPR xspe_mem_workers "${xspe_mem_mib} / 1024")
if(xspe_mem_workers LESS xspe_cores)
    set(xspe_cores ${xspe_mem_workers})
endif()
if(xspe_cores LESS 1)
    set(xspe_cores 1)
endif()
set(XSPE_CTIL_WORKERS ${xspe_cores} CACHE STRING "the workers of ctil's plan searches in the build (ctil --workers)")
# where a pair's plan search keeps its plans for the next build or test that reads the same (XSPE_SEARCH_CACHE)
include(cmake/searchcache.cmake)
# where ctil keeps whole runs for the next build that reads the same (XSPE_CTIL_CACHE, XSPE_CTIL_CACHE_MAX)
include(cmake/ctilcache.cmake)
# the Vulkan limits: <build>/gen/vklimits.{lisp,h} (XSPE_VK_LIMITS, XSPE_VK_API, XSPE_VK_GPU)
include(cmake/vklimits.cmake)
# <build>/gen/buildmodel.{h,lisp}: the families' values (cmake/buildmodel.cmake)
xspe_model_write()
# the Metal limits: <build>/gen/mtllimits.{lisp,h} (XSPE_MTL_LIMITS, XSPE_MTL_FAMILY, XSPE_MTL_GPU)
include(cmake/mtllimits.cmake)
# the building CPU's x86-64 features and cost model: <build>/gen/hostcpu.{lisp,h} (XSPE_X86_FEATURES)
include(cmake/hostcpu.cmake)
# the building GPU's cost model (XSPE_COST_GPU=auto), from the Vulkan device above
include(cmake/hostgpu.cmake)

# the C compiler as scripts and tests run it on generated C (-DCC=${XSPE_CC}: a list),
# with the build's headers (<build>/gen/vklimits.h)
set(XSPE_CC ${CMAKE_C_COMPILER} ${XSPE_NATIVE_CFLAGS} -I${XSPE_GEN_DIR})
# ... as one -DCC= argument: ${XSPE_CC_ARG} in add_test, "${XSPE_CC_ARG}" in set() of a list
string(REPLACE ";" "\\;" xspe_cc_escaped "${XSPE_CC}")
set(XSPE_CC_ARG "-DCC=${xspe_cc_escaped}")

# ctil (Clisp TranspILer): the build-time transpiler (Common Lisp machine description -> C99)
add_subdirectory(tools/ctil)
# default machine before the per-machine cmake scripts that inspect XSPE_MACHINE
set(XSPE_MACHINE ps3 CACHE STRING "the machine: src/sys/<machine> or src/sys/<family>/<board>")
set(XSPE_OS_DIR ${PROJECT_SOURCE_DIR}/src/os)
include(cmake/machine.cmake)
xspe_resolve_machine(${PROJECT_SOURCE_DIR}/src/sys "${XSPE_MACHINE}")
# the slots of the build's work (XSPE_GPUS, by default auto: sw and every GPU; docs/multigpu.md): after the build
# models and machine resolution, before anything reads XSPE_GPU, which becomes the first GPU slot's host
include(cmake/gpuslots.cmake)
# the PS1 BIOS's Kanji font, fetched (cmake/cpmfile.cmake): <build>/gen/ps1font.lisp
include(cmake/ps1.cmake)
# Horizon's tables, made from ScarletNX and committed (remade only with XSPE_REGEN), before the binary that loads them;
include(cmake/horizon.cmake)
# the 3DS's shared font stand-in
include(cmake/ctr.cmake)
# the Vita's NID table, the same way
include(cmake/vita.cmake)
# the Xbox's kernel exports, the same way
include(cmake/xbox.cmake)
# the Windows DLLs' exports (src/sys/win32), the same way (patched only with XSPE_REGEN)
include(cmake/win32.cmake)
# the Orbis libraries' functions by NID, the same way (made again only with XSPE_REGEN)
include(cmake/orbis.cmake)
# the PS3's firmware fonts' open stand-ins, fetched: <build>/gen/ps3font.lisp
include(cmake/ps3.cmake)
# Horizon's shared font stand-ins, from ScarletNX's files: <build>/gen/xspe_plfont.c (XSPE_PL_FONT_DIR)
include(cmake/plfont.cmake)
# the C compiler to the C bitcode (tools/xcc): built by default on native hosts (off on cross/DOS/LV2/XCC builds).
# Before the kit, which has a twin by it
if(CMAKE_CROSSCOMPILING OR XSPE_PLATFORM STREQUAL "dos" OR XSPE_PLATFORM STREQUAL "lv2" OR CMAKE_C_COMPILER_ID STREQUAL "XCC")
    set(xspe_build_xcc_default OFF)
else()
    set(xspe_build_xcc_default ON)
endif()
option(XSPE_BUILD_XCC "build tools/xcc, the C compiler to the C bitcode of src/isa/cbc" ${xspe_build_xcc_default})
include(cmake/kit.cmake)
option(XSPE_BUILD_XMB_LISP "Build the standalone Lisp cross-bar on native kit resolutes" OFF)
if(XSPE_BUILD_XMB_LISP)
    add_subdirectory(tools/gui/src)
endif()
set(XSPE_XMB_RELEASE "" CACHE STRING "The Lisp cross-bar as C for the releases of other systems: windows (tools/gui/src/release.cmake)")
if(XSPE_XMB_RELEASE)
    include(tools/gui/src/release.cmake)
endif()
# the MS-DOS loader XSPE.COM (XSPE_PLATFORM=dos programs run under it)
add_subdirectory(tools/dosload)
# the target isameas: a cost model measured on this machine's CPU (tools/isameas/README.md)
add_subdirectory(tools/isameas)
# a synthetic emuMMC for Atmosphère from a firmware's NCAs (the Switch's lle runs: docs/run.md)
add_subdirectory(tools/emummc)
# the ACPI tools from src/lib/acpi: acpidis, acpiasm, acpichk (tools/acpi). Only the tests use them, so a build
# without tests leaves them out of all; `ninja acpiasm` (or a target that depends on one) still builds them.
if(XSPE_ENABLE_TESTING)
    add_subdirectory(tools/acpi)
else()
    add_subdirectory(tools/acpi EXCLUDE_FROM_ALL)
endif()
set(XSPE_UCAS_DIR "" CACHE PATH "a ucas checkout, for tools/costgen and ucas differential tests")
# the generators in Lisp (tools/isagen), each one's settings in its sources.cmake: those that read only the
# repository in every build, those that read another project's files only with XSPE_REGEN
include(tools/isagen/isagen.cmake)
include(tools/isagen/sources.cmake)
if(XSPE_REGEN)
    add_subdirectory(tools/sdmgen)
    add_subdirectory(tools/gcngen)
    add_subdirectory(tools/mtlgen)
    add_subdirectory(tools/sailscaf)
    if(XSPE_UCAS_DIR)
        add_subdirectory(tools/costgen)
    endif()
endif()
if(XSPE_BUILD_XCC)
    add_subdirectory(tools/xcc)
    # a C bitcode program ahead of time (tools/cbcaot), with xcc's images
    add_subdirectory(tools/cbcaot)
endif()
# the devicetree tools (tools/fdt): xdtc, xfdtdump, xfdtget and xfdtput, from src/lib/fdt: not built by default
# (src/lib/fdt itself is there for the machines either way)
option(XSPE_BUILD_FDT "build tools/fdt, the devicetree tools lowered from src/lib/fdt" OFF)
if(XSPE_BUILD_FDT)
    add_subdirectory(tools/fdt)
endif()
# the price of Vulkan commands on this machine's GPU (tools/vkcost/README.md): not built by default
option(XSPE_BUILD_VKCOST "build tools/vkcost, the Vulkan command cost harness" OFF)
if(XSPE_BUILD_VKCOST)
    add_subdirectory(tools/vkcost)
endif()
if(XSPE_ENABLE_TESTING)
    add_subdirectory(tests)
endif()
# the build's GPU's driver alone for every test (XSPE_VK_ICD, cmake/vkgpuid.cmake): no test reaches another GPU
if(XSPE_ENABLE_TESTING AND XSPE_VK_ICD)
    xspe_vk_icd_test_env(${PROJECT_SOURCE_DIR})
endif()
# every test requires the fixture that stops a ctest run naming no tests (cmake/ctestscope.cmake)
if(XSPE_ENABLE_TESTING)
    include(cmake/ctestscope.cmake)
    xspe_ctest_scope(${PROJECT_SOURCE_DIR})
endif()
# configure-time cache health summary (cmake/cache_summary.cmake)
include(cmake/cache_summary.cmake)
xspe_cache_summary()
