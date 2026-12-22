# SPDX-License-Identifier: GPL-3.0-or-later
# dosplat.cmake: the emulator binary for MS-DOS (XSPE_PLATFORM=dos, XSPE_HOST=i386), included by
# cmake/kit.cmake in place of the unix binary. The machine is lowered with the dos resolute
# (tools/ctil/resolute/dos: ctil -R dos; the calls of Vulkan's presenter, in a build that has one, are answered by
# src/hostisa/gpu/none.lisp), compiled freestanding for XSPE_I386_HOST_MARCH_IS and linked by ld.lld to
# a static i386 ELF at 0x80400000: <build>/<prefix>.<console>.<model>.<mode> (cmake/kit.cmake), which the loader XSPE.COM runs
# (tools/dosload/README.md). Guest memory is one window (XSPE_HOST_MEM=window, at most 1 GiB, at
# 0x40000000), or the 256 MiB regions of XSPE_HOST_MEM_REGIONS each at its own address, guest = host
# (XSPE_HOST_MEM=regions; not regions 8 to 11 and 15, the loader's and the resolute's: dos.h). No SDL 3,
# FFmpeg, Vulkan or host threads (cmake/switch.cmake turns them off).
# dos_kit_target(<kit.c>): the target ${XSPE_PREFIX}.
if(NOT CMAKE_C_COMPILER_ID MATCHES "Clang")
    message(FATAL_ERROR "XSPE_PLATFORM=dos needs clang (its -m32 freestanding output and ld.lld): ${CMAKE_C_COMPILER_ID}")
endif()
find_program(XSPE_LLD NAMES ld.lld ld.lld-19 ld.lld-18)
if(NOT XSPE_LLD)
    message(FATAL_ERROR "XSPE_PLATFORM=dos needs ld.lld (XSPE_LLD)")
endif()
if(XSPE_HOST_MEM STREQUAL "window" AND XSPE_HOST_MEM_WINDOW GREATER 1073741824)
    message(FATAL_ERROR "XSPE_PLATFORM=dos: guest memory's window is at most 1 GiB (XSPE_HOST_MEM_WINDOW <= 1073741824)")
endif()
if(XSPE_HOST_MEM STREQUAL "regions")
    math(EXPR xspe_dos_regions_bad "${XSPE_HOST_MEM_REGIONS} & 0x8F00" OUTPUT_FORMAT HEXADECIMAL)
    if(NOT xspe_dos_regions_bad STREQUAL "0x0")
        message(FATAL_ERROR "XSPE_PLATFORM=dos: XSPE_HOST_MEM_REGIONS=${XSPE_HOST_MEM_REGIONS} holds regions of "
            "${xspe_dos_regions_bad}, the loader's and the resolute's (8 to 11 and 15, tools/ctil/resolute/dos/dos.h)")
    endif()
    set(xspe_dos_mem CTIL_MEM_REGIONS=${XSPE_HOST_MEM_REGIONS})
else()
    set(xspe_dos_mem CTIL_MEM_WINDOW=${XSPE_HOST_MEM_WINDOW}u)
endif()
set(XSPE_DOS_LIBDIR /usr/lib32 CACHE PATH "the 32-bit libcompiler_rt.a a DOS binary links (its 64-bit integer division) (FreeBSD: /usr/lib32)")

include(${PROJECT_SOURCE_DIR}/tools/dosload/dosprog.cmake)

function(dos_kit_target kit_c kit_host_h)
    set(rt ${PROJECT_SOURCE_DIR}/tools/ctil/resolute)
    # the audio host's files (XSPE_AUDIO_HOST: tools/dosload/dosprog.cmake dos_audio)
    dos_audio("${XSPE_AUDIO_HOST_IS}" ${rt} audio_srcs audio_def)
    add_executable(${XSPE_PREFIX} ${kit_c} ${kit_host_h} ${rt}/dos/dos.c ${rt}/dos/dosrt.c ${rt}/dos/vdpci.c ${rt}/dos/isa.c
        ${rt}/dos/dosaud.c ${audio_srcs})
    # the same name as on unix, kit.n64.vr4300.hle (cmake/kit.cmake), with no .elf: DOS sees its 8.3 part
    set_target_properties(${XSPE_PREFIX} PROPERTIES OUTPUT_NAME ${XSPE_KIT_NAME})
    set_source_files_properties(${kit_c} PROPERTIES COMPILE_OPTIONS
        "-Wno-unused-variable;-Wno-unused-label;-Wno-unused-parameter;-Wno-unused-function;-Wno-unused-but-set-variable")
    # (after the native flags of add_compile_options: the last -march is the one the compiler takes)
    target_compile_options(${XSPE_PREFIX} PRIVATE -m32 -march=${XSPE_I386_HOST_MARCH_IS} -ffreestanding -fno-pic
        -fno-stack-protector -O2 -Wall -Wextra)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_PREFIX=${XSPE_PREFIX}
        "CTIL_ENV_PREFIX=\"${xspe_env_prefix}_\"" "CTIL_HOST_H=\"${XSPE_PREFIX}_host.h\"" ${xspe_dos_mem} CTIL_ONE_THREAD ${audio_def})
    # the input host (XSPE_INPUT_HOST: dos, the default, or none; docs/hid.md): dos.c includes hiddos.c unless
    # CTIL_INPUT_NONE
    string(TOUPPER ${XSPE_INPUT_HOST_IS} xspe_ih_u)
    target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_INPUT_${xspe_ih_u})
    # a handheld's one player holds any of the host's pads (hid.c)
    if(XSPE_MACHINE_KIND STREQUAL "handheld")
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_HID_ONE_PLAYER)
    endif()
    # the CPU's pictures (XSPE_GPU=sw) straight into the VBE linear framebuffer (dosscr.c, docs/window.md "The direct
    # display"), the machine's screens arranged in it (CTIL_SCREENS, CTIL_SCREEN_RECTS)
    if(XSPE_GPU STREQUAL "sw")
        xspe_screen_defs(xspe_dos_sdefs)
        target_compile_definitions(${XSPE_PREFIX} PRIVATE CTIL_DOS_VBE ${xspe_dos_sdefs})
    endif()
    target_include_directories(${XSPE_PREFIX} PRIVATE ${CMAKE_BINARY_DIR} ${rt}/dos ${rt}/unix ${rt}/common ${rt}/vulkan ${XSPE_GEN_DIR})
    target_link_options(${XSPE_PREFIX} PRIVATE -m32 -nostdlib -static -fuse-ld=lld --ld-path=${XSPE_LLD}
        -Wl,-e,_start -Wl,--image-base=0x80400000 -Wl,-z,max-page-size=4096 -Wl,-z,norelro -Wl,--no-dynamic-linker)
    target_link_libraries(${XSPE_PREFIX} PRIVATE ${XSPE_DOS_LIBDIR}/libcompiler_rt.a)
    add_dependencies(${XSPE_PREFIX} vk_limits)
endfunction()
