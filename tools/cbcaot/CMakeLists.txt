# SPDX-License-Identifier: GPL-3.0-or-later
# cbcaot: a C bitcode program ahead of time (src/rec/aot.lisp): IMAGE, made by xcc --native --exe, to an ELF
# object of the cbcx86 pair's blocks. The runtime an object links with (runtime.lisp, runtime.c), lowered in
# the native memory mode (XSPE_CBC_NATIVE, CTIL_WMEM_NATIVE): cbcaot_rt with its main and the resolute, for an
# image with an entry; cbcaot_lib with the resolute and no main (CTIL_NO_MAIN), for a host program (a kit)
# that enters an image without one through its thunks. The runtime's C takes a prefix of its own, aot, so
# that a kit's own names (kit_rec_step, kit_state) and its resolute's stay apart from the runtime's. The
# object calls by SysV: x86-64 hosts with the unix resolute only. Built with tools/xcc (-DXSPE_BUILD_XCC=ON).
# cbcaot_a64 is the same translator with the A64 host's recompiler (the cbc guest layer, host-neutral aot.lisp): run here, it
# writes AArch64 objects and executables for Linux and Android, with the runtime cbcaot_exe_a64, which an
# AArch64 C compiler that links static executables builds (XSPE_XCC_A64_CC; tools/xcc/README.md, N3 and N6).
if(NOT CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|AMD64|amd64|aarch64|arm64|ARM64|riscv64)$")
    return()
endif()
if(NOT XSPE_PLATFORM STREQUAL "unix" AND NOT (XSPE_PLATFORM STREQUAL "win32" AND NOT CMAKE_SYSTEM_PROCESSOR STREQUAL "riscv64"))
    return()
endif()
set(cbcaot_host_a64 OFF)
set(cbcaot_host_rv64 OFF)
if(APPLE AND CMAKE_OSX_ARCHITECTURES MATCHES "^(x86_64|amd64)$")
    set(cbcaot_host_a64 OFF)
elseif(APPLE AND CMAKE_OSX_ARCHITECTURES MATCHES "^(arm64|aarch64)$")
    set(cbcaot_host_a64 ON)
elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "^(aarch64|arm64|ARM64)$")
    set(cbcaot_host_a64 ON)
elseif(CMAKE_SYSTEM_PROCESSOR STREQUAL "riscv64")
    set(cbcaot_host_rv64 ON)
endif()
set(cbcaot_gen ${CMAKE_CURRENT_BINARY_DIR})
configure_file(model.lisp.in ${cbcaot_gen}/model.lisp @ONLY)
# cbcaot_exe, the runtime that cbcaot --exec copies into each executable (src/rec/elfexe.lisp, src/rec/peexe.lisp)
if(WIN32)
    set(cbcaot_exe_path ${cbcaot_gen}/cbcaot_exe.exe)
else()
    set(cbcaot_exe_path ${cbcaot_gen}/cbcaot_exe)
endif()
configure_file(exepath.lisp.in ${cbcaot_gen}/exepath.lisp @ONLY)
set(cbcaot_base ${XSPE_CORE} ${cbcaot_gen}/model.lisp ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/lib/hosts.lisp ${PROJECT_SOURCE_DIR}/src/run/package.lisp
    ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${XSPE_CBC})
# the translators' own: the windows (window.lisp) are instructions to their decoder and their search, so they come before
# the bitcode's executor; the runtimes have none
set(cbcaot_tool_base ${cbcaot_base})
list(FIND cbcaot_tool_base ${PROJECT_SOURCE_DIR}/src/isa/cbc/exec.lisp cbcaot_exec_at)
if(cbcaot_exec_at EQUAL -1)
    message(FATAL_ERROR "tools/cbcaot: src/isa/cbc/exec.lisp is not among the bitcode's files (XSPE_CBC)")
endif()
list(INSERT cbcaot_tool_base ${cbcaot_exec_at} ${CMAKE_CURRENT_SOURCE_DIR}/window.lisp)
set(cbcaot_lisp ${cbcaot_tool_base} ${XSPE_X86} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_CBCX86})
foreach(f package regmap)
    list(APPEND cbcaot_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_regmap(cbcaot_lisp "${cbcaot_gen}" cbc x86)
foreach(f hosts emit ../isa/x86/shortwords emitx86 vec space gen genx86 block lcode guest place)
    list(APPEND cbcaot_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_guest(cbcaot_lisp "${cbcaot_gen}" cbc x86)
foreach(f elfout elfexe coffout peexe machout)
    list(APPEND cbcaot_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
list(APPEND cbcaot_lisp ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/core/crypto/sha1.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/sha256.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/dosexe.lisp ${CMAKE_CURRENT_SOURCE_DIR}/dwarf.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/elfso.lisp ${CMAKE_CURRENT_SOURCE_DIR}/machoexe.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/win64-x86.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp ${CMAKE_CURRENT_SOURCE_DIR}/recolour.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/switch.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/syslin.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/idiom.lisp ${CMAKE_CURRENT_SOURCE_DIR}/fpreg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/winpass.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/elfstandalone.lisp ${cbcaot_gen}/exepath.lisp ${CMAKE_CURRENT_SOURCE_DIR}/main.lisp)
# cbcaot_a64: the A64 host's layer in the x86 one's place (src/rec/files.cmake's order for XSPE_HOST=a64)
if(cbcaot_host_a64)
    set(cbcaot_exe_path ${cbcaot_gen}/cbcaot_exe)
else()
    set(cbcaot_exe_path ${cbcaot_gen}/cbcaot_exe_a64)
endif()
configure_file(exepath.lisp.in ${cbcaot_gen}/exepath-a64.lisp @ONLY)
# the plans: the cbc guest layer for any host (src/isel/guest-cbc.lisp; src/rec/guest.lisp's REC-HOST-TILINGS), no pair file
set(cbcaot_a64_lisp ${cbcaot_tool_base} ${XSPE_A64} ${XSPE_ISEL_CORE} ${XSPE_ISEL_A64} ${PROJECT_SOURCE_DIR}/src/isel/guest-cbc.lisp)
foreach(f package regmap)
    list(APPEND cbcaot_a64_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_regmap(cbcaot_a64_lisp "${cbcaot_gen}" cbc a64)
foreach(f hosts emit emita64 vec space gen gena64 block lcode guest)
    list(APPEND cbcaot_a64_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_guest(cbcaot_a64_lisp "${cbcaot_gen}" cbc a64)
foreach(f elfout elfexe coffout peexe machout)
    list(APPEND cbcaot_a64_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
list(APPEND cbcaot_a64_lisp ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/core/crypto/sha1.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/sha256.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/dosexe.lisp ${CMAKE_CURRENT_SOURCE_DIR}/dwarf.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/elfso.lisp ${CMAKE_CURRENT_SOURCE_DIR}/machoexe.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp ${CMAKE_CURRENT_SOURCE_DIR}/recolour.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/switch.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/syslin.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/idiom.lisp ${CMAKE_CURRENT_SOURCE_DIR}/fpreg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/winpass.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/elfstandalone.lisp ${cbcaot_gen}/exepath-a64.lisp ${CMAKE_CURRENT_SOURCE_DIR}/main.lisp)
# cbcaot_rv64: the RV64G host's layer (src/rec/files.cmake's order for XSPE_HOST=rv64), zero pair file
if(cbcaot_host_rv64)
    set(cbcaot_exe_path ${cbcaot_gen}/cbcaot_exe)
else()
    set(cbcaot_exe_path ${cbcaot_gen}/cbcaot_exe_rv64)
endif()
configure_file(exepath.lisp.in ${cbcaot_gen}/exepath-rv64.lisp @ONLY)
xspe_rv64_files(cbcaot_rv64_isa rv64g)
set(cbcaot_rv64_lisp ${cbcaot_tool_base} ${cbcaot_rv64_isa} ${XSPE_ISEL_CORE} ${XSPE_ISEL_RV64}
    ${PROJECT_SOURCE_DIR}/src/isel/guest-cbc.lisp)
foreach(f package regmap)
    list(APPEND cbcaot_rv64_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_regmap(cbcaot_rv64_lisp "${cbcaot_gen}" cbc rv64)
foreach(f hosts emit emitrv64 gen genrv64 block lcode guest)
    list(APPEND cbcaot_rv64_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
xspe_rec_auto_guest(cbcaot_rv64_lisp "${cbcaot_gen}" cbc rv64)
foreach(f elfout elfexe coffout peexe machout)
    list(APPEND cbcaot_rv64_lisp ${PROJECT_SOURCE_DIR}/src/rec/${f}.lisp)
endforeach()
list(APPEND cbcaot_rv64_lisp ${PROJECT_SOURCE_DIR}/src/lib/util.lisp ${PROJECT_SOURCE_DIR}/src/core/crypto/sha1.lisp
    ${PROJECT_SOURCE_DIR}/src/core/crypto/sha256.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/dosexe.lisp ${CMAKE_CURRENT_SOURCE_DIR}/dwarf.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/elfso.lisp ${CMAKE_CURRENT_SOURCE_DIR}/machoexe.lisp
    ${PROJECT_SOURCE_DIR}/src/rec/aot.lisp ${CMAKE_CURRENT_SOURCE_DIR}/recolour.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/switch.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/syslin.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/idiom.lisp ${CMAKE_CURRENT_SOURCE_DIR}/fpreg.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/winpass.lisp
    ${CMAKE_CURRENT_SOURCE_DIR}/elfstandalone.lisp ${cbcaot_gen}/exepath-rv64.lisp ${CMAKE_CURRENT_SOURCE_DIR}/main.lisp)
set(cbcaot_lib_lisp ${cbcaot_base} ${CMAKE_CURRENT_SOURCE_DIR}/runtime.lisp)
set(cbcaot_rt_lisp ${cbcaot_lib_lisp} ${CMAKE_CURRENT_SOURCE_DIR}/runtime-main.lisp)
# the runtime's prefix (aot.lisp names its step aot_rec_step)
set(cbcaot_prefix_cbcaot ${XSPE_PREFIX})
set(cbcaot_prefix_cbcaot_a64 ${XSPE_PREFIX})
set(cbcaot_prefix_cbcaot_rv64 ${XSPE_PREFIX})
set(cbcaot_prefix_cbcaot_rt aot)
set(cbcaot_prefix_cbcaot_lib aot)
# with XSPE_TOOLS_CC=xcc, ctil is made by xcc through cbcaot: ctil2, the same program by the build's C compiler,
# lowers cbcaot and its runtimes (tools/ctil/CMakeLists.txt)
if(XSPE_TOOLS_CC STREQUAL "xcc")
    set(cbcaot_ctil ctil2)
else()
    set(cbcaot_ctil ctil)
endif()
foreach(t cbcaot cbcaot_a64 cbcaot_rv64 cbcaot_rt cbcaot_lib)
    add_custom_command(OUTPUT ${cbcaot_gen}/${t}.c
        COMMAND $<TARGET_FILE:${cbcaot_ctil}> @${xspe_ctilw_rsp} --emit ${cbcaot_gen}/${t}.c ${xspe_ctil_cache_args}
            --prefix ${cbcaot_prefix_${t}} ${${t}_lisp}
        DEPENDS ${cbcaot_ctil} ${xspe_ctilw_rsp} ${${t}_lisp} ${PROJECT_SOURCE_DIR}/tools/ctil/lisp/prelude.lisp
        COMMENT "ctil: ${t} to C"
        VERBATIM)
endforeach()
if(WIN32)
    set(cbcaot_res_srcs ${xspe_rt}/win32/win32.c ${xspe_rt}/unix/media.c)
    set(cbcaot_res_inc ${xspe_rt}/common ${xspe_rt}/win32 ${xspe_rt}/unix ${XSPE_GEN_DIR})
    set(cbcaot_res_libs ws2_32 winmm)
    set(cbcaot_exe_def ${CMAKE_CURRENT_SOURCE_DIR}/cbcaot_exe.def)
else()
    find_package(Threads REQUIRED)
    set(cbcaot_res_srcs ${xspe_rt}/unix/unix.c ${xspe_rt}/unix/media.c ${xspe_rt}/unix/oss.c)
    set(cbcaot_res_inc ${xspe_rt}/common ${xspe_rt}/unix ${XSPE_GEN_DIR})
    set(cbcaot_res_libs m Threads::Threads)
    set(cbcaot_exe_def)
endif()
add_executable(cbcaot ${cbcaot_gen}/cbcaot.c ${cbcaot_res_srcs})
add_executable(cbcaot_a64 ${cbcaot_gen}/cbcaot_a64.c ${cbcaot_res_srcs})
add_executable(cbcaot_rv64 ${cbcaot_gen}/cbcaot_rv64.c ${cbcaot_res_srcs})
add_library(cbcaot_rt STATIC ${cbcaot_gen}/cbcaot_rt.c runtime.c ${cbcaot_res_srcs})
add_library(cbcaot_lib STATIC ${cbcaot_gen}/cbcaot_lib.c runtime.c ${cbcaot_res_srcs})
# The runtime of an executable that cbcaot writes (L1, X1, N4, N5): linked once static at 0x70000000 (1.75 GiB:
# above the images at 64 KiB, below 2 GiB for the small code model) with the CBCLINK1 link table that cbcaot --exec
# fills. On Linux (x86-64, AArch64, RV64), linux_rt.c + linux_rt.ld build freestanding with -nostdlib so no
# static system C library (libc.a) or GNU ld -Ttext-segment flag is required; Windows exports runtime symbols via
# cbcaot_exe.def in the PE Export Directory (N4); macOS builds a dynamic Mach-O executable with -Wl,-export_dynamic
# alongside libcbcaot_lib.dylib (N5); other Unix hosts fall back to runtime.c + unix.c.
set(cbcaot_prefix_cbcaot_exe aot)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    add_executable(cbcaot_exe ${cbcaot_gen}/cbcaot_rt.c linux_rt.c)
    set_target_properties(cbcaot_exe PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${cbcaot_gen}
        LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/linux_rt.ld)
    target_compile_definitions(cbcaot_exe PRIVATE CTIL_PREFIX=aot "CTIL_ENV_PREFIX=\"AOT_\""
        CTIL_WMEM_NATIVE=1 CTIL_NO_STOP_GRACE CBCAOT_EXEC)
    target_include_directories(cbcaot_exe PRIVATE ${xspe_rt}/common ${xspe_rt}/unix ${XSPE_GEN_DIR} ${CMAKE_CURRENT_SOURCE_DIR})
    target_compile_options(cbcaot_exe PRIVATE ${XSPE_HOST_C_FLAGS} -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0
        -fno-stack-protector -fno-asynchronous-unwind-tables -fno-unwind-tables)
    if(cbcaot_host_a64)
        check_c_compiler_flag(-mno-outline-atomics XSPE_CC_NO_OUTLINE_ATOMICS)
        if(XSPE_CC_NO_OUTLINE_ATOMICS)
            target_compile_options(cbcaot_exe PRIVATE -mno-outline-atomics)
        endif()
    endif()
    set_source_files_properties(linux_rt.c PROPERTIES COMPILE_OPTIONS "-fno-builtin")
    target_link_options(cbcaot_exe PRIVATE -nostdlib -static -no-pie
        "-Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/linux_rt.ld" -Wl,--build-id=none)
else()
    add_executable(cbcaot_exe ${cbcaot_gen}/cbcaot_rt.c runtime.c ${cbcaot_res_srcs} ${cbcaot_exe_def})
    set_target_properties(cbcaot_exe PROPERTIES RUNTIME_OUTPUT_DIRECTORY ${cbcaot_gen})
    if(WIN32)
        if(MSVC)
            target_link_options(cbcaot_exe PRIVATE /BASE:0x70000000)
        else()
            target_link_options(cbcaot_exe PRIVATE -Wl,--image-base,0x70000000 -Wl,--export-all-symbols -Wl,-s)
        endif()
    elseif(APPLE)
        # macOS has no static libSystem and Apple ld64 does not take -Ttext-segment: build cbcaot_exe as a dynamic
        # Mach-O executable with exported runtime symbols, alongside libcbcaot_lib.dylib (CBCAOT_SHARED) for
        # Mach-O binaries written by cbcaot/cbcaot_a64 --macho (N5).
        target_link_options(cbcaot_exe PRIVATE -Wl,-export_dynamic)
    else()
        execute_process(COMMAND ${CMAKE_C_COMPILER} -Wl,--version OUTPUT_VARIABLE cbcaot_host_ld ERROR_VARIABLE cbcaot_host_ld)
        if(cbcaot_host_ld MATCHES "LLD")
            set(cbcaot_exe_base -Wl,--image-base=0x70000000)
        else()
            set(cbcaot_exe_base -Wl,-Ttext-segment=0x70000000)
        endif()
        target_link_options(cbcaot_exe PRIVATE -static -no-pie ${cbcaot_exe_base})
    endif()
    target_compile_definitions(cbcaot_exe PRIVATE CTIL_PREFIX=aot "CTIL_ENV_PREFIX=\"AOT_\""
        CTIL_WMEM_NATIVE=1 CTIL_NO_STOP_GRACE CBCAOT_EXEC)
    target_include_directories(cbcaot_exe PRIVATE ${cbcaot_res_inc} ${CMAKE_CURRENT_SOURCE_DIR})
    target_compile_options(cbcaot_exe PRIVATE ${XSPE_HOST_C_FLAGS})
    target_link_libraries(cbcaot_exe PRIVATE ${cbcaot_res_libs})
endif()
foreach(t cbcaot cbcaot_a64 cbcaot_rv64 cbcaot_rt cbcaot_lib)
    string(TOUPPER ${cbcaot_prefix_${t}} env)
    target_compile_definitions(${t} PRIVATE CTIL_PREFIX=${cbcaot_prefix_${t}} "CTIL_ENV_PREFIX=\"${env}_\"")
    target_include_directories(${t} PRIVATE ${cbcaot_res_inc})
    target_compile_options(${t} PRIVATE ${XSPE_HOST_C_FLAGS})
    target_link_libraries(${t} PRIVATE ${cbcaot_res_libs})
endforeach()
# a program run by cbcaot_rt's main never asks host_stop_requested: SIGTERM ends it at once (unix.c)
target_compile_definitions(cbcaot_rt PRIVATE CTIL_WMEM_NATIVE=1 CTIL_NO_STOP_GRACE)
target_compile_definitions(cbcaot_lib PRIVATE CTIL_WMEM_NATIVE=1 CTIL_NO_MAIN)
if(NOT cbcaot_host_a64 AND NOT cbcaot_host_rv64 AND NOT MSVC)
    # cbcaot_exe is copied into every --exec binary including -march=x86-64 binaries (C7):
    # build the static runtime for baseline x86-64 so it never introduces instructions past --features.
    target_compile_options(cbcaot_exe PRIVATE -march=x86-64 -mtune=generic)
endif()
target_include_directories(cbcaot_rt PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_include_directories(cbcaot_lib PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
# the generated C: what it does not use is normal; the runtime's host functions declared for it
set_source_files_properties(${cbcaot_gen}/cbcaot.c ${cbcaot_gen}/cbcaot_a64.c ${cbcaot_gen}/cbcaot_rv64.c PROPERTIES COMPILE_OPTIONS
    "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
set_source_files_properties(${cbcaot_gen}/cbcaot_rt.c ${cbcaot_gen}/cbcaot_lib.c PROPERTIES COMPILE_OPTIONS
    "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable;-include;${CMAKE_CURRENT_SOURCE_DIR}/runtime.h")
# cbcaot_bench (not built by default): bench/*.c by the build's C compiler at -O2, gcc at -O2 and xcc + cbcaot,
# their instructions:u and outputs side by side (bench.cmake) in xcc-bench/report.{csv,md,png}
add_custom_target(cbcaot_bench
    COMMAND ${CMAKE_COMMAND} -DCC=${CMAKE_C_COMPILER} -DXCC=$<TARGET_FILE:xcc> -DCBCAOT=$<TARGET_FILE:cbcaot>
        -DRT=$<TARGET_FILE:cbcaot_rt> -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_BINARY_DIR}/xcc-bench
        -P ${CMAKE_CURRENT_SOURCE_DIR}/bench.cmake
    DEPENDS xcc cbcaot cbcaot_rt
    COMMENT "cbcaot: bench/*.c by cc -O2, gcc -O2 and xcc + cbcaot"
    USES_TERMINAL
    VERBATIM)
# cbcaot_lib_xcc (not built by default, R2): libcbcaot_lib_xcc.a built entirely by xcc -c and xcc --ar
# with zero system C compiler or system headers (tools/xcc/README.md, R2).
if(NOT WIN32 AND TARGET xcc)
    set(cbcaot_lib_xcc_flags -DCTIL_PREFIX=aot "-DCTIL_ENV_PREFIX=\"AOT_\"" -DCTIL_WMEM_NATIVE=1 -DCTIL_NO_MAIN
        -I${xspe_rt}/common -I${xspe_rt}/unix -I${XSPE_GEN_DIR} -I${CMAKE_CURRENT_SOURCE_DIR})
    set(cbcaot_lib_xcc_objs)
    foreach(spec
            "cbcaot_lib|${cbcaot_gen}/cbcaot_lib.c"
            "runtime|${CMAKE_CURRENT_SOURCE_DIR}/runtime.c"
            "unix|${xspe_rt}/unix/unix.c"
            "media|${xspe_rt}/unix/media.c"
            "oss|${xspe_rt}/unix/oss.c")
        string(REPLACE "|" ";" parts "${spec}")
        list(GET parts 0 tag)
        list(GET parts 1 src)
        set(extra)
        if(tag STREQUAL "cbcaot_lib")
            set(extra -include ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h)
        endif()
        set(obj ${cbcaot_gen}/xcc_obj/${tag}.o)
        add_custom_command(OUTPUT ${obj}
            COMMAND ${CMAKE_COMMAND} -E make_directory ${cbcaot_gen}/xcc_obj
            COMMAND ${CMAKE_COMMAND} -E env PATH=/nonexistent $<TARGET_FILE:xcc>
                ${cbcaot_lib_xcc_flags} ${extra} -c ${src} -o ${obj}
            DEPENDS xcc ${src} ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
            COMMENT "xcc (R2): ${tag}.c -> ${tag}.o"
            VERBATIM)
        list(APPEND cbcaot_lib_xcc_objs ${obj})
    endforeach()
    add_custom_command(OUTPUT ${cbcaot_gen}/libcbcaot_lib_xcc.a
        COMMAND ${CMAKE_COMMAND} -E rm -f ${cbcaot_gen}/libcbcaot_lib_xcc.a
        COMMAND ${CMAKE_COMMAND} -E env PATH=/nonexistent $<TARGET_FILE:xcc>
            --ar rcs ${cbcaot_gen}/libcbcaot_lib_xcc.a ${cbcaot_lib_xcc_objs}
        DEPENDS xcc ${cbcaot_lib_xcc_objs}
        COMMENT "xcc (R2): archive libcbcaot_lib_xcc.a"
        VERBATIM)
    add_custom_target(cbcaot_lib_xcc DEPENDS ${cbcaot_gen}/libcbcaot_lib_xcc.a)
endif()
if(APPLE)
    # libcbcaot_lib.dylib: shared runtime for cbcaot/cbcaot_a64 --macho executables on macOS (N5)
    add_library(cbcaot_lib_macos SHARED ${cbcaot_gen}/cbcaot_rt.c runtime.c unix-shared.c
        ${xspe_rt}/unix/media.c ${xspe_rt}/unix/oss.c)
    set_target_properties(cbcaot_lib_macos PROPERTIES OUTPUT_NAME cbcaot_lib
        LIBRARY_OUTPUT_DIRECTORY ${cbcaot_gen}
        INSTALL_NAME_DIR "@loader_path"
        BUILD_WITH_INSTALL_NAME_DIR ON)
    target_compile_definitions(cbcaot_lib_macos PRIVATE CTIL_PREFIX=aot "CTIL_ENV_PREFIX=\"AOT_\""
        CTIL_WMEM_NATIVE=1 CTIL_NO_STOP_GRACE CBCAOT_SHARED)
    target_include_directories(cbcaot_lib_macos PRIVATE ${xspe_rt}/common ${xspe_rt}/unix ${XSPE_GEN_DIR}
        ${CMAKE_CURRENT_SOURCE_DIR})
    target_compile_options(cbcaot_lib_macos PRIVATE ${XSPE_HOST_C_FLAGS})
    target_link_libraries(cbcaot_lib_macos PRIVATE m Threads::Threads)
    if(cbcaot_host_a64)
        add_dependencies(cbcaot_a64 cbcaot_exe cbcaot_lib_macos)
    else()
        add_dependencies(cbcaot cbcaot_exe cbcaot_lib_macos)
    endif()
elseif(cbcaot_host_a64)
    if(NOT WIN32)
        # libcbcaot_lib_a64.so: shared runtime for cbcaot_a64 --shared on native AArch64 hosts (N2b/N2c)
        add_library(cbcaot_lib_a64 SHARED ${cbcaot_gen}/cbcaot_rt.c runtime.c unix-shared.c
            ${xspe_rt}/unix/media.c ${xspe_rt}/unix/oss.c)
        set_target_properties(cbcaot_lib_a64 PROPERTIES OUTPUT_NAME cbcaot_lib_a64
            LIBRARY_OUTPUT_DIRECTORY ${cbcaot_gen})
        target_compile_definitions(cbcaot_lib_a64 PRIVATE CTIL_PREFIX=aot "CTIL_ENV_PREFIX=\"AOT_\""
            CTIL_WMEM_NATIVE=1 CTIL_NO_STOP_GRACE CBCAOT_SHARED)
        target_include_directories(cbcaot_lib_a64 PRIVATE ${xspe_rt}/common ${xspe_rt}/unix ${XSPE_GEN_DIR}
            ${CMAKE_CURRENT_SOURCE_DIR})
        target_compile_options(cbcaot_lib_a64 PRIVATE ${XSPE_HOST_C_FLAGS})
        target_link_libraries(cbcaot_lib_a64 PRIVATE m Threads::Threads)
        add_dependencies(cbcaot_a64 cbcaot_exe cbcaot_lib_a64)
    else()
        add_dependencies(cbcaot_a64 cbcaot_exe)
    endif()
elseif(cbcaot_host_rv64)
    add_dependencies(cbcaot_rv64 cbcaot_exe)
else()
    add_dependencies(cbcaot cbcaot_exe)
endif()
# cbcaot_exe_a64, the runtime of cbcaot_a64's executables: runtime.c, the unix resolute and cbcaot_rt's C (the
# same Lisp as cbcaot_exe's), compiled and linked static at 1.75 GiB by XSPE_XCC_A64_CC, an AArch64 C compiler
# with its C library (the NDK's aarch64-linux-android<API>-clang, or a cross GCC); lld places it by --image-base,
# GNU ld by -Ttext-segment. Without it cbcaot_a64 --exec takes --runtime FILE, and xcc's link for AArch64 one
# beside it (cbcaot_exe_a64)
set(XSPE_XCC_A64_CC "" CACHE STRING
    "an AArch64 C compiler that links static executables, for cbcaot_exe_a64 (tools/xcc/README.md, N6)")
if(XSPE_XCC_A64_CC)
    separate_arguments(cbcaot_a64_cc UNIX_COMMAND "${XSPE_XCC_A64_CC}")
    if(XSPE_XCC_A64_CC MATCHES "android")
        set(xa_xcc_libs -lm)
    else()
        set(xa_xcc_libs -lm -lpthread)
    endif()
    # X1: cbcaot_exe_a64 links freestanding with linux_rt.c + linux_rt.ld (-nostdlib, no static libc.a needed)
    set(cbcaot_a64_flags -DCBCAOT_EXEC -DCTIL_PREFIX=aot "-DCTIL_ENV_PREFIX=\"AOT_\"" -DCTIL_WMEM_NATIVE=1
        -DCTIL_NO_STOP_GRACE -I${xspe_rt}/common -I${xspe_rt}/unix -I${XSPE_GEN_DIR} -I${CMAKE_CURRENT_SOURCE_DIR}
        -O2 -std=c99 -ffp-contract=off -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0
        -fno-stack-protector -fno-asynchronous-unwind-tables -fno-unwind-tables)
    execute_process(COMMAND ${cbcaot_a64_cc} -mno-outline-atomics -x c -c /dev/null -o /dev/null
        RESULT_VARIABLE cbcaot_a64_no_oa_rc OUTPUT_QUIET ERROR_QUIET)
    if(cbcaot_a64_no_oa_rc EQUAL 0)
        list(APPEND cbcaot_a64_flags -mno-outline-atomics)
    endif()
    add_custom_command(OUTPUT ${cbcaot_gen}/cbcaot_exe_a64
        COMMAND ${cbcaot_a64_cc} ${cbcaot_a64_flags} -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter
            -Wno-unused-function -Wno-unused-but-set-variable -include ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
            -c ${cbcaot_gen}/cbcaot_rt.c -o ${cbcaot_gen}/cbcaot_rt_a64.o
        COMMAND ${cbcaot_a64_cc} ${cbcaot_a64_flags} -fno-builtin
            -c ${CMAKE_CURRENT_SOURCE_DIR}/linux_rt.c -o ${cbcaot_gen}/linux_rt_a64.o
        COMMAND ${cbcaot_a64_cc} -nostdlib -static -no-pie "-Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/linux_rt.ld"
            -Wl,--build-id=none -o ${cbcaot_gen}/cbcaot_exe_a64
            ${cbcaot_gen}/cbcaot_rt_a64.o ${cbcaot_gen}/linux_rt_a64.o
        DEPENDS ${cbcaot_gen}/cbcaot_rt.c ${CMAKE_CURRENT_SOURCE_DIR}/linux_rt.c
            ${CMAKE_CURRENT_SOURCE_DIR}/linux_rt.ld ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
        COMMENT "cbcaot: cbcaot_exe_a64, freestanding AArch64 runtime (X1), by ${XSPE_XCC_A64_CC}"
        VERBATIM)
    add_custom_target(cbcaot_a64_runtime DEPENDS ${cbcaot_gen}/cbcaot_exe_a64)
    add_dependencies(cbcaot_a64 cbcaot_a64_runtime)
    # libcbcaot_lib_a64.so, the shared runtime of cbcaot_a64 --shared libraries (N2c): exports aot_rec_step,
    # aot_cbc_sys, cbc_aot_call, and cbc_aot_shared_main for kits dlopen'd on Android SDK 29+ or Linux arm64
    set(cbcaot_a64_so_srcs ${CMAKE_CURRENT_SOURCE_DIR}/runtime.c ${CMAKE_CURRENT_SOURCE_DIR}/unix-shared.c
        ${xspe_rt}/unix/media.c ${xspe_rt}/unix/oss.c)
    set(cbcaot_a64_so_flags -fPIC -DCBCAOT_SHARED -DCTIL_PREFIX=aot "-DCTIL_ENV_PREFIX=\"AOT_\"" -DCTIL_WMEM_NATIVE=1
        -DCTIL_NO_STOP_GRACE -I${xspe_rt}/common -I${xspe_rt}/unix -I${XSPE_GEN_DIR} -I${CMAKE_CURRENT_SOURCE_DIR}
        -O2 -std=c99 -ffp-contract=off)
    add_custom_command(OUTPUT ${cbcaot_gen}/libcbcaot_lib_a64.so
        COMMAND ${cbcaot_a64_cc} ${cbcaot_a64_so_flags} -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter
            -Wno-unused-function -Wno-unused-but-set-variable -include ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
            -c ${cbcaot_gen}/cbcaot_rt.c -o ${cbcaot_gen}/cbcaot_rt_a64_pic.o
        COMMAND ${cbcaot_a64_cc} ${cbcaot_a64_so_flags} -shared -Wl,-soname,libcbcaot_lib_a64.so
            -o ${cbcaot_gen}/libcbcaot_lib_a64.so
            ${cbcaot_gen}/cbcaot_rt_a64_pic.o ${cbcaot_a64_so_srcs} ${xa_xcc_libs}
        DEPENDS ${cbcaot_gen}/cbcaot_rt.c ${cbcaot_a64_so_srcs} ${xspe_rt}/unix/unix.c ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
        COMMENT "cbcaot: libcbcaot_lib_a64.so, the shared runtime of AArch64 --shared libraries, by ${XSPE_XCC_A64_CC}"
        VERBATIM)
    add_custom_target(cbcaot_a64_shared_runtime DEPENDS ${cbcaot_gen}/libcbcaot_lib_a64.so)
    add_dependencies(cbcaot_a64 cbcaot_a64_shared_runtime)
    # xcc-a64/: xcc for AArch64 hosts, as a phone runs it (N2): xcc and cbcaot_a64 built by XSPE_XCC_A64_CC (both
    # lowered to C by ctil, xcc with default target aarch64-aapcs and no baked-in paths), the runtimes and xcc's
    # library beside them (README.md, "With no system C compiler")
    set(xa ${CMAKE_BINARY_DIR}/xcc-a64)
    set(xa_xcc ${PROJECT_SOURCE_DIR}/tools/xcc)
    file(GLOB xa_libc ${xa_xcc}/libc/*.c)
    string(TOUPPER ${XSPE_PREFIX} xa_env)
    add_custom_command(OUTPUT ${cbcaot_gen}/xcc_a64.c
        COMMAND $<TARGET_FILE:${cbcaot_ctil}> --set xcc-host-target-name=aarch64-aapcs --set xcc-host-linux=1
            --set xcc-text=134217728 --emit ${cbcaot_gen}/xcc_a64.c --prefix xcc ${XCC_LISP_SRCS}
        DEPENDS ${cbcaot_ctil} ${XCC_LISP_SRCS}
        COMMENT "ctil: xcc for AArch64 hosts to C"
        VERBATIM)
    add_custom_command(OUTPUT ${xa}/xcc ${xa}/cbcaot_a64 ${xa}/cbcaot_exe_a64 ${xa}/libcbcaot_lib_a64.so
        COMMAND ${CMAKE_COMMAND} -E make_directory ${xa}/libc
        COMMAND ${cbcaot_a64_cc} -DCTIL_PREFIX=xcc "-DCTIL_ENV_PREFIX=\"XCC_\"" -I${xspe_rt}/common
            -I${xspe_rt}/unix -O2 -std=c99 -ffp-contract=off -w -static -o ${xa}/xcc
            ${cbcaot_gen}/xcc_a64.c ${xspe_rt}/unix/unix.c ${xspe_rt}/unix/media.c ${xspe_rt}/unix/oss.c ${xa_xcc_libs}
        COMMAND ${cbcaot_a64_cc} -DCTIL_PREFIX=${XSPE_PREFIX} "-DCTIL_ENV_PREFIX=\"${xa_env}_\"" -I${xspe_rt}/common
            -I${xspe_rt}/unix -I${XSPE_GEN_DIR} -O2 -std=c99 -ffp-contract=off -Wno-unused-variable -Wno-unused-label
            -Wno-unused-parameter -Wno-unused-function -Wno-unused-but-set-variable -static -o ${xa}/cbcaot_a64
            ${cbcaot_gen}/cbcaot_a64.c ${xspe_rt}/unix/unix.c ${xspe_rt}/unix/media.c ${xspe_rt}/unix/oss.c ${xa_xcc_libs}
        COMMAND ${CMAKE_COMMAND} -E copy ${cbcaot_gen}/cbcaot_exe_a64 ${xa}/cbcaot_exe_a64
        COMMAND ${CMAKE_COMMAND} -E copy ${cbcaot_gen}/libcbcaot_lib_a64.so ${xa}/libcbcaot_lib_a64.so
        COMMAND ${CMAKE_COMMAND} -E copy ${xa_libc} ${xa_xcc}/libc/README.md ${xa}/libc/
        DEPENDS ${cbcaot_gen}/xcc_a64.c ${xa_libc} ${cbcaot_gen}/cbcaot_a64.c ${cbcaot_gen}/cbcaot_exe_a64
            ${cbcaot_gen}/libcbcaot_lib_a64.so
        COMMENT "cbcaot: xcc-a64/, xcc for AArch64 hosts, by ${XSPE_XCC_A64_CC}"
        VERBATIM)
    add_custom_target(xcc_a64_dist DEPENDS ${xa}/xcc ${xa}/cbcaot_a64 ${xa}/cbcaot_exe_a64 ${xa}/libcbcaot_lib_a64.so)
endif()

# Cross-built Windows runtimes and xcc distributions (N4, mirrored from XSPE_XCC_A64_CC):
# XSPE_XCC_WIN64_CC (e.g. x86_64-w64-mingw32-clang) builds cbcaot_exe_win64.exe and xcc-win64/;
# XSPE_XCC_WINARM64_CC (e.g. aarch64-w64-mingw32-clang) builds cbcaot_exe_winarm64.exe and xcc-winarm64/.
set(XSPE_XCC_WIN64_CC "" CACHE STRING
    "a Windows x86-64 C cross-compiler (llvm-mingw / MinGW-w64) for cbcaot_exe_win64.exe and xcc-win64/")
set(XSPE_XCC_WINARM64_CC "" CACHE STRING
    "a Windows ARM64 C cross-compiler (llvm-mingw) for cbcaot_exe_winarm64.exe and xcc-winarm64/")

function(xspe_cbcaot_win_dist slug cc_str tgt_name cbcaot_src cbcaot_bin exe_bin)
    separate_arguments(wcc UNIX_COMMAND "${cc_str}")
    set(wdir ${CMAKE_BINARY_DIR}/xcc-${slug})
    set(wxcc ${PROJECT_SOURCE_DIR}/tools/xcc)
    file(GLOB wlibc ${wxcc}/libc/*.c)
    string(TOUPPER ${XSPE_PREFIX} wenv)
    set(wrt_srcs ${CMAKE_CURRENT_SOURCE_DIR}/runtime.c ${xspe_rt}/win32/win32.c ${xspe_rt}/unix/media.c)
    set(wflags -DCBCAOT_EXEC -DCTIL_PREFIX=aot "-DCTIL_ENV_PREFIX=\"AOT_\"" -DCTIL_WMEM_NATIVE=1
        -DCTIL_NO_STOP_GRACE -I${xspe_rt}/common -I${xspe_rt}/win32 -I${xspe_rt}/unix -I${XSPE_GEN_DIR}
        -I${CMAKE_CURRENT_SOURCE_DIR} -O2 -std=c99 -ffp-contract=off ${ARGN})
    add_custom_command(OUTPUT ${cbcaot_gen}/${exe_bin}
        COMMAND ${wcc} ${wflags} -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter
            -Wno-unused-function -Wno-unused-but-set-variable -include ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
            -c ${cbcaot_gen}/cbcaot_rt.c -o ${cbcaot_gen}/cbcaot_rt_${slug}.o
        COMMAND ${wcc} ${wflags} -Wl,--image-base,0x70000000 -Wl,-s -o ${cbcaot_gen}/${exe_bin}
            ${cbcaot_gen}/cbcaot_rt_${slug}.o ${wrt_srcs} ${CMAKE_CURRENT_SOURCE_DIR}/cbcaot_exe.def -lws2_32 -lwinmm
        DEPENDS ${cbcaot_gen}/cbcaot_rt.c ${wrt_srcs} ${CMAKE_CURRENT_SOURCE_DIR}/runtime.h
            ${CMAKE_CURRENT_SOURCE_DIR}/cbcaot_exe.def
        COMMENT "cbcaot: ${exe_bin}, Windows PE32+ runtime (${slug}), by ${cc_str}"
        VERBATIM)
    add_custom_target(cbcaot_${slug}_runtime DEPENDS ${cbcaot_gen}/${exe_bin})
    add_custom_command(OUTPUT ${cbcaot_gen}/xcc_${slug}.c
        COMMAND $<TARGET_FILE:${cbcaot_ctil}> --set xcc-host-target-name=${tgt_name} --set xcc-host-win32=1
            --set xcc-text=134217728 --emit ${cbcaot_gen}/xcc_${slug}.c --prefix xcc ${XCC_LISP_SRCS}
        DEPENDS ${cbcaot_ctil} ${XCC_LISP_SRCS}
        COMMENT "ctil: xcc for Windows (${slug}) to C"
        VERBATIM)
    add_custom_command(OUTPUT ${wdir}/xcc.exe ${wdir}/${cbcaot_bin} ${wdir}/${exe_bin}
        COMMAND ${CMAKE_COMMAND} -E make_directory ${wdir}/libc
        COMMAND ${wcc} -DCTIL_PREFIX=xcc "-DCTIL_ENV_PREFIX=\"XCC_\"" -I${xspe_rt}/common -I${xspe_rt}/win32
            -I${xspe_rt}/unix -O2 -std=c99 -ffp-contract=off -w -o ${wdir}/xcc.exe
            ${cbcaot_gen}/xcc_${slug}.c ${xspe_rt}/win32/win32.c ${xspe_rt}/unix/media.c -lws2_32 -lwinmm
        COMMAND ${wcc} -DCTIL_PREFIX=${XSPE_PREFIX} "-DCTIL_ENV_PREFIX=\"${wenv}_\"" -I${xspe_rt}/common
            -I${xspe_rt}/win32 -I${xspe_rt}/unix -I${XSPE_GEN_DIR} -O2 -std=c99 -ffp-contract=off
            -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function
            -Wno-unused-but-set-variable -o ${wdir}/${cbcaot_bin}
            ${cbcaot_gen}/${cbcaot_src} ${xspe_rt}/win32/win32.c ${xspe_rt}/unix/media.c -lws2_32 -lwinmm
        COMMAND ${CMAKE_COMMAND} -E copy ${cbcaot_gen}/${exe_bin} ${wdir}/${exe_bin}
        COMMAND ${CMAKE_COMMAND} -E copy ${wlibc} ${wxcc}/libc/README.md ${wdir}/libc/
        DEPENDS ${cbcaot_gen}/xcc_${slug}.c ${wlibc} ${cbcaot_gen}/${cbcaot_src} ${cbcaot_gen}/${exe_bin}
        COMMENT "cbcaot: xcc-${slug}/, xcc for Windows (${slug}), by ${cc_str}"
        VERBATIM)
    add_custom_target(xcc_${slug}_dist DEPENDS ${wdir}/xcc.exe ${wdir}/${cbcaot_bin} ${wdir}/${exe_bin})
endfunction()

if(XSPE_XCC_WIN64_CC)
    xspe_cbcaot_win_dist(win64 "${XSPE_XCC_WIN64_CC}" x86_64-win64 cbcaot.c cbcaot.exe cbcaot_exe_win64.exe
        -march=x86-64 -mtune=generic)
endif()
if(XSPE_XCC_WINARM64_CC)
    xspe_cbcaot_win_dist(winarm64 "${XSPE_XCC_WINARM64_CC}" aarch64-aapcs cbcaot_a64.c cbcaot_a64.exe
        cbcaot_exe_winarm64.exe)
endif()
