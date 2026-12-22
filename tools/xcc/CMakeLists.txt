# SPDX-License-Identifier: GPL-3.0-or-later
# xcc: C source to the C bitcode of src/isa/cbc (tools/xcc/README.md). Written in the static subset of Lisp
# (tools/xcc/src/), lowered to C by ctil, and built only with -DXSPE_BUILD_XCC=ON.
# cpumodel.lisp: the tree's CPU cost models, which -march, -mtune and -mcpu name (cpumodel.cmake, #1895)
set(SRC ${PROJECT_SOURCE_DIR})
set(OUT ${CMAKE_CURRENT_BINARY_DIR}/gen/cpumodel.h)
set(OUT_LISP ${CMAKE_CURRENT_BINARY_DIR}/gen/cpumodel.lisp)
include(${CMAKE_CURRENT_SOURCE_DIR}/cpumodel.cmake)
set(XCC_CPUMODEL_LISP ${OUT_LISP})
# targets.lisp: C targets derived from src/core/abi.lisp + src/isa/* (targets.cmake)
set(OUT ${CMAKE_CURRENT_BINARY_DIR}/gen/targets.h)
set(OUT_LISP ${CMAKE_CURRENT_BINARY_DIR}/gen/targets.lisp)
include(${CMAKE_CURRENT_SOURCE_DIR}/targets.cmake)
set(XCC_TARGETS_LISP ${OUT_LISP})
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${XCC_CPUMODEL_INPUTS} ${XCC_TARGETS_INPUTS}
    ${CMAKE_CURRENT_SOURCE_DIR}/cpumodel.cmake ${CMAKE_CURRENT_SOURCE_DIR}/targets.cmake
    ${PROJECT_SOURCE_DIR}/src/isa/x86/cost)

set(xcc_lisp)
foreach(f src/core/package.lisp src/core/types.lisp src/core/bits.lisp src/core/host.lisp src/core/console.lisp
        src/core/setting.lisp src/core/mem.lisp src/core/float.lisp src/lib/package.lisp src/lib/hosts.lisp
        src/run/package.lisp src/run/hosts.lisp
        tools/xcc/ebnf/package.lisp tools/xcc/ebnf/read.lisp tools/xcc/ebnf/first.lisp tools/xcc/ebnf/emit.lisp
        tools/xcc/src/package.lisp tools/xcc/src/text.lisp tools/xcc/src/str.lisp gen_targets tools/xcc/src/target.lisp
        gen_cpumodel tools/xcc/src/cpu.lisp tools/xcc/src/ppdata.lisp tools/xcc/src/pp.lisp tools/xcc/src/ppexpr.lisp
        tools/xcc/src/ppdir.lisp tools/xcc/src/ar.lisp tools/xcc/src/ctype.lisp tools/xcc/src/ast.lisp
        tools/xcc/src/parse.lisp tools/xcc/src/pdecl.lisp tools/xcc/src/pwarn.lisp tools/xcc/src/lower.lisp
        tools/xcc/src/opt.lisp tools/xcc/src/optsaves.lisp tools/xcc/src/optframe.lisp tools/xcc/src/opttail.lisp
        tools/xcc/src/lobj.lisp tools/xcc/src/lreg.lisp
        tools/xcc/src/lexpr.lisp tools/xcc/src/linl.lisp tools/xcc/src/lstmt.lisp tools/xcc/src/lout.lisp tools/xcc/src/main.lisp)
    if(f STREQUAL "gen_targets")
        list(APPEND xcc_lisp ${XCC_TARGETS_LISP})
    elseif(f STREQUAL "gen_cpumodel")
        list(APPEND xcc_lisp ${XCC_CPUMODEL_LISP})
    else()
        list(APPEND xcc_lisp ${PROJECT_SOURCE_DIR}/${f})
    endif()
endforeach()
# shared with tools/cbcaot (xcc_a64_dist) and tests/xcc (xcc_nodirs)
set(XCC_LISP_SRCS "${xcc_lisp}" CACHE INTERNAL "Lisp sources of tools/xcc")
set(XCC_HOST_TARGET_INDEX "${XCC_HOST_TARGET_INDEX}" CACHE INTERNAL "Default host target index of tools/xcc")

# the host OS, default target index, text room (128 MiB for large generated C such as kit.c), and build-tree paths
if(APPLE)
    if(CMAKE_OSX_ARCHITECTURES MATCHES "^(arm64|aarch64)$"
       OR (NOT CMAKE_OSX_ARCHITECTURES AND CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64)$"))
        set(xcc_host_target_arg --set xcc-host-target-name=aarch64-darwin)
    else()
        set(xcc_host_target_arg --set xcc-host-target-name=x86_64-darwin)
    endif()
elseif(WIN32 OR XSPE_PLATFORM STREQUAL "win32")
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64)$")
        set(xcc_host_target_arg --set xcc-host-target-name=aarch64-aapcs)
    else()
        set(xcc_host_target_arg --set xcc-host-target-name=x86_64-win64)
    endif()
else()
    set(xcc_host_target_arg --set xcc-host-target=${XCC_HOST_TARGET_INDEX})
endif()
set(xcc_set ${xcc_host_target_arg}
    --set xcc-text=16777216
    --set xcc-sbuf=2097152
    --set xcc-tok-t=25165824
    --set xcc-nodes=8388608
    --set xcc-lists=8388608
    --set xcc-words=25165824
    --set "xcc-libc-dir=${CMAKE_CURRENT_SOURCE_DIR}/libc")
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    list(APPEND xcc_set --set xcc-host-linux=1)
elseif(APPLE)
    list(APPEND xcc_set --set xcc-host-apple=1)
elseif(WIN32 OR XSPE_PLATFORM STREQUAL "win32")
    list(APPEND xcc_set --set xcc-host-win32=1)
endif()
if(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64|aarch64|arm64|ARM64)$" AND (XSPE_PLATFORM STREQUAL "unix" OR WIN32 OR XSPE_PLATFORM STREQUAL "win32"))
    list(APPEND xcc_set --set "xcc-cbcaot=${CMAKE_BINARY_DIR}/tools/cbcaot/cbcaot${CMAKE_EXECUTABLE_SUFFIX}"
        --set "xcc-cbcaot-a64=${CMAKE_BINARY_DIR}/tools/cbcaot/cbcaot_a64${CMAKE_EXECUTABLE_SUFFIX}")
endif()

# with XSPE_TOOLS_CC=xcc, ctil is made by xcc through cbcaot: ctil2 lowers xcc (as tools/cbcaot does)
if(XSPE_TOOLS_CC STREQUAL "xcc")
    set(xcc_ctil ctil2)
else()
    set(xcc_ctil ctil)
endif()
set(xcc_rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
add_custom_command(OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/xcc.c
    COMMAND $<TARGET_FILE:${xcc_ctil}> ${xcc_set} --emit ${CMAKE_CURRENT_BINARY_DIR}/xcc.c --prefix xcc ${xcc_lisp}
    DEPENDS ${xcc_ctil} ${xcc_lisp}
    COMMENT "ctil: tools/xcc (Lisp) to C"
    VERBATIM)
if(WIN32 OR XSPE_PLATFORM STREQUAL "win32")
    add_executable(xcc ${CMAKE_CURRENT_BINARY_DIR}/xcc.c ${xcc_rt}/win32/win32.c ${xcc_rt}/unix/media.c)
    target_include_directories(xcc PRIVATE ${xcc_rt}/common ${xcc_rt}/win32 ${xcc_rt}/unix)
    target_link_libraries(xcc PRIVATE ws2_32 winmm)
else()
    add_executable(xcc ${CMAKE_CURRENT_BINARY_DIR}/xcc.c ${xcc_rt}/unix/unix.c ${xcc_rt}/unix/media.c
        ${xcc_rt}/unix/oss.c)
    target_include_directories(xcc PRIVATE ${xcc_rt}/common ${xcc_rt}/unix)
    find_package(Threads REQUIRED)
    target_link_libraries(xcc PRIVATE m Threads::Threads)
endif()
set_target_properties(xcc PROPERTIES C_STANDARD 99 C_STANDARD_REQUIRED ON C_EXTENSIONS OFF)
target_compile_options(xcc PRIVATE -ffp-contract=off -w)
target_compile_definitions(xcc PRIVATE CTIL_PREFIX=xcc "CTIL_ENV_PREFIX=\"XCC_\"")
