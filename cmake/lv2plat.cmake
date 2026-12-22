# SPDX-License-Identifier: GPL-3.0-or-later
# lv2plat.cmake: the emulator binary for the PS3's GameOS (XSPE_PLATFORM=lv2, XSPE_HOST=ppc; docs/ps3-host.md),
# included by cmake/kit.cmake in place of the unix binary. As cmake/dosplat.cmake does for MS-DOS, the build stays the
# building system's own: ctil and the generators are its programs, and only the kit is compiled for the PPU, with no
# SDK: clang and ld.lld (tools/lv2/lv2prog.cmake). The machine is lowered with the lv2 resolute
# (tools/ctil/resolute/lv2) and the screen resolute (lv2/scrlv2.c), whose window is XSPE_WINDOW_HOST's.
# Guest memory is a window of XSPE_HOST_MEM_WINDOW bytes of addresses, of which the console has RAM for a part: the
# machine says which parts of its memory it uses (XSPE_MACHINE_MEM_PARTS in its machine.cmake, 0xOFFSET+MIB each), and
# the resolute puts RAM behind those alone (gen/lv2parts.h: CTIL_LV2_PARTS, {offset, MiB}, ...).
# lv2_kit_target(<kit.c>): the target ${XSPE_PREFIX}.
if(NOT CMAKE_C_COMPILER_ID STREQUAL "Clang")
    message(FATAL_ERROR "XSPE_PLATFORM=lv2 needs clang (its powerpc64 output), not ${CMAKE_C_COMPILER_ID}")
endif()
get_filename_component(xspe_lv2_ccdir "${CMAKE_C_COMPILER}" DIRECTORY)
find_program(XSPE_LLD NAMES ld.lld ld.lld-23 HINTS "${xspe_lv2_ccdir}")
if(NOT XSPE_LLD)
    message(FATAL_ERROR "XSPE_PLATFORM=lv2 needs ld.lld (XSPE_LLD)")
endif()
if(NOT XSPE_MACHINE_INTERP)
    message(FATAL_ERROR "XSPE_PLATFORM=lv2 has no code cache for the recompiler yet (docs/ps3-host.md, \"Phase 2\"): "
        "-DXSPE_MACHINE_INTERP=ON")
endif()
if(NOT XSPE_MACHINE_MEM_PARTS)
    message(FATAL_ERROR "XSPE_PLATFORM=lv2: src/sys/${XSPE_MACHINE_PATH}/machine.cmake does not say which parts of "
        "guest memory the machine uses (XSPE_MACHINE_MEM_PARTS)")
endif()
set(xspe_lv2_parts)
set(xspe_lv2_mib 0)
foreach(p ${XSPE_MACHINE_MEM_PARTS})
    if(NOT p MATCHES "^(0x[0-9A-Fa-f]+)\\+([1-9][0-9]*)$")
        message(FATAL_ERROR "XSPE_MACHINE_MEM_PARTS: ${p} is not 0xOFFSET+MIB")
    endif()
    set(xspe_lv2_at ${CMAKE_MATCH_1})
    set(xspe_lv2_n ${CMAKE_MATCH_2})
    math(EXPR xspe_lv2_low "${xspe_lv2_at} & 0xFFFFF")
    math(EXPR xspe_lv2_end "${xspe_lv2_at} + ${xspe_lv2_n} * 1048576")
    if(NOT xspe_lv2_low EQUAL 0 OR xspe_lv2_end GREATER XSPE_HOST_MEM_WINDOW)
        message(FATAL_ERROR "XSPE_MACHINE_MEM_PARTS: ${p} is not whole MiB inside the window of "
            "${XSPE_HOST_MEM_WINDOW} bytes (XSPE_HOST_MEM_WINDOW)")
    endif()
    list(APPEND xspe_lv2_parts "{${xspe_lv2_at}u,${xspe_lv2_n}u}")
    math(EXPR xspe_lv2_mib "${xspe_lv2_mib} + ${xspe_lv2_n}")
endforeach()
list(JOIN xspe_lv2_parts "," xspe_lv2_parts)
# in a header of the build, not a -D: a compiler launcher's shell takes its braces for brace expansion
file(CONFIGURE OUTPUT ${CMAKE_BINARY_DIR}/gen/lv2parts.h CONTENT
    "/* XSPE_MACHINE_MEM_PARTS=${XSPE_MACHINE_MEM_PARTS} (cmake/lv2plat.cmake): each part's offset and MiB */\n#define CTIL_LV2_PARTS ${xspe_lv2_parts}\n")
message(STATUS "LV2: ${xspe_lv2_mib} MiB of guest memory in a window of ${XSPE_HOST_MEM_WINDOW} bytes")

include(${PROJECT_SOURCE_DIR}/tools/lv2/lv2prog.cmake)

# the host functions that src/os/lv2/host.lisp has are its, in the place of the same ones in C
option(XSPE_LV2_LISP_HOST "LV2: the host functions written in Lisp (src/os/lv2/host.lisp) in the place of the C ones" OFF)
if(XSPE_LV2_LISP_HOST)
    xspe_lv2_lisp_host(xspe_host_layers ${PROJECT_SOURCE_DIR})
endif()

function(lv2_kit_target kit_c)
    set(rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
    # LV2's numbers and the firmware functions' NIDs, from the PS3's own description
    set(nums ${XSPE_GEN_DIR}/lv2nums.h)
    xspe_lv2_nums(nums_in ${PROJECT_SOURCE_DIR})
    list(JOIN nums_in "|" nums_arg)
    add_custom_command(OUTPUT ${nums}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${nums_arg}"
            -DOUT=${nums} -P ${PROJECT_SOURCE_DIR}/tools/isagen/buildgen.cmake
        DEPENDS ctil ${nums_in} ${PROJECT_SOURCE_DIR}/tools/isagen/buildgen.cmake
        COMMENT "tools/lv2: LV2's syscall numbers and NIDs"
        VERBATIM)
    set(srcs ${rt}/lv2/start.c ${rt}/lv2/lv2.c ${rt}/lv2/lv2rt.c ${rt}/lv2/scrlv2.c)
    set_source_files_properties(${rt}/lv2/lv2rt.c PROPERTIES COMPILE_OPTIONS -fno-builtin)
    set(defs)
    # the audio, input and window hosts' files (cmake/switch.cmake refuses one that is not written)
    if(XSPE_AUDIO_HOST_IS STREQUAL "lv2_audio")
        list(APPEND srcs ${rt}/lv2/audlv2.c)
    endif()
    if(XSPE_INPUT_HOST_IS STREQUAL "lv2_pad")
        list(APPEND srcs ${rt}/lv2/padlv2.c)
    endif()
    # the firmware's functions that these files and the window host's declare (LV2_PRX), and no others: a module the
    # table names is loaded with the program
    set(callers ${srcs})
    if(XSPE_WINDOW_HOST_IS MATCHES "^lv2_")
        xspe_window_lv2(window_srcs ${rt})
        list(APPEND callers ${window_srcs})
    endif()
    set(imp ${XSPE_GEN_DIR}/lv2imp.S)
    xspe_lv2_imports(imp_in ${PROJECT_SOURCE_DIR})
    list(JOIN imp_in "|" imp_arg)
    list(JOIN callers "," imp_set)
    add_custom_command(OUTPUT ${imp}
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> "-DINPUT=${imp_arg}" "-DSETS=callers=${imp_set}"
            -DOUT=${imp} -P ${PROJECT_SOURCE_DIR}/tools/isagen/buildgen.cmake
        DEPENDS ctil ${imp_in} ${callers} ${PROJECT_SOURCE_DIR}/tools/isagen/buildgen.cmake
        COMMENT "tools/lv2: the firmware functions the kit imports"
        VERBATIM)
    # assembly that includes lv2nums.h, through the C compiler: no language of its own for one file
    set_source_files_properties(${imp} PROPERTIES LANGUAGE C COMPILE_OPTIONS "-x;assembler-with-cpp"
        OBJECT_DEPENDS ${nums})
    add_executable(${XSPE_PREFIX} ${kit_c} ${nums} ${srcs} ${imp})
    set_target_properties(${XSPE_PREFIX} PROPERTIES OUTPUT_NAME ${XSPE_KIT_NAME} SUFFIX .elf)
    set_source_files_properties(${kit_c} PROPERTIES COMPILE_OPTIONS
        "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
    # the building CPU's flags (XSPE_NATIVE_CFLAGS, add_compile_options) are another CPU's: off
    get_target_property(opts ${XSPE_PREFIX} COMPILE_OPTIONS)
    if(opts)
        list(REMOVE_ITEM opts ${XSPE_NATIVE_CFLAGS})
        set_target_properties(${XSPE_PREFIX} PROPERTIES COMPILE_OPTIONS "${opts}")
    endif()
    target_compile_options(${XSPE_PREFIX} PRIVATE ${XSPE_LV2_CFLAGS} -O2 -g0 -Wall -Wextra)
    string(TOUPPER ${XSPE_AUDIO_HOST_IS} audio_u)
    string(TOUPPER ${XSPE_INPUT_HOST_IS} input_u)
    string(TOUPPER ${XSPE_FILE_HOST_IS} file_u)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_PREFIX=${XSPE_PREFIX}
        "CTIL_ENV_PREFIX=\"${xspe_env_prefix}_\"" CTIL_ONE_THREAD CTIL_WINDOW_NO_VULKAN
        CTIL_MEM_WINDOW=${XSPE_HOST_MEM_WINDOW}u
        CTIL_AUDIO_HOST="${XSPE_AUDIO_HOST_IS}" CTIL_AUDIO_${audio_u} CTIL_INPUT_${input_u} CTIL_FILE_${file_u} ${defs})
    # a handheld's one player holds any of the console's pads (hid.c)
    if(XSPE_MACHINE_KIND STREQUAL "handheld")
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_HID_ONE_PLAYER)
    endif()
    if(XSPE_AUDIO_FREE)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_AUDIO_PACE_FREE)
    endif()
    if(XSPE_LV2_LISP_HOST)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_LV2_LISP_HOST)
    endif()
    if(XSPE_MEDIA_HOST_IS STREQUAL "lisp")
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_MEDIA_LISP)
    endif()
    xspe_window_target(${XSPE_PREFIX} ${rt} ${rt} OFF)
    target_include_directories(${XSPE_PREFIX} PRIVATE ${rt}/lv2 ${rt}/common ${rt}/unix ${rt}/screen ${XSPE_GEN_DIR})
    # the C library's headers for a program with none (string.h, math.h)
    target_include_directories(${XSPE_PREFIX} SYSTEM PRIVATE ${rt}/common/inc)
    # clang passes the link on: ld.lld's own flags behind -Wl
    xspe_lv2_ldflags(ld ${rt}/lv2/lv2.ld)
    list(JOIN ld "," ld)
    # (for a target with no system clang has the building system's gcc link, so the link is Linux's, of which nothing
    # else is taken)
    target_link_options(${XSPE_PREFIX} PRIVATE --target=powerpc64-unknown-linux-gnu -mabi=elfv2 -nostdlib -static
        --ld-path=${XSPE_LLD} "-Wl,${ld}")
    set_property(TARGET ${XSPE_PREFIX} APPEND PROPERTY LINK_DEPENDS ${rt}/lv2/lv2.ld)
    # whether a console takes the program: the packer's question, asked of each link
    find_program(XSPE_PYTHON3 python3)
    if(XSPE_PYTHON3)
        add_custom_command(TARGET ${XSPE_PREFIX} POST_BUILD VERBATIM
            COMMAND ${XSPE_PYTHON3} ${PROJECT_SOURCE_DIR}/tools/lv2/lv2pack.py check $<TARGET_FILE:${XSPE_PREFIX}>)
    else()
        message(WARNING "LV2: no python3, so nobody asks whether a console takes the program (tools/lv2/lv2pack.py)")
    endif()
endfunction()
