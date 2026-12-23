# SPDX-License-Identifier: GPL-3.0-or-later
# lv2mem.cmake: the PS3's main memory as a build for its GameOS shares it out (XSPE_PLATFORM=lv2), included by
# cmake/switch.cmake before it writes the build's model: the Lisp and the C take the numbers from here.
#   xspe_lv2_parts     the machine's parts (XSPE_MACHINE_MEM_PARTS, 0xOFFSET+MIB each) as C: {offset,MiB},...
#   xspe_lv2_mib       their MiB together
#   xspe_lv2_code_mib  the recompiler's code region: what is left, 64 MiB at most
# The region lies in the program's own code segment, the only memory there that may run (tools/ctil/resolute/lv2/codelv2.c), and
# LV2 gives a program that segment, all of it, before its first instruction: its size is the build's to say, not the run's.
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

# a console with HEN has 209 (docs/ps3-host.md); 200 leaves room for one that has less
set(XSPE_LV2_RAM_MIB 200 CACHE STRING "LV2: the MiB of main memory to reckon with, of those that GameOS leaves a program")
if(NOT XSPE_LV2_RAM_MIB MATCHES "^[1-9][0-9]*$")
    message(FATAL_ERROR "XSPE_LV2_RAM_MIB=${XSPE_LV2_RAM_MIB}: a number of MiB")
endif()
# the kit itself takes about 12 (its code and data, the recompiler's tables; 11.4 for the N64's, measured); 32 more stay free, for its threads' stacks,
# the buffers of the picture and the sound, and what GameOS takes of its own accord
set(xspe_lv2_kit_mib 12)
set(xspe_lv2_free_mib 32)
math(EXPR xspe_lv2_code_mib "${XSPE_LV2_RAM_MIB} - ${xspe_lv2_mib} - ${xspe_lv2_kit_mib} - ${xspe_lv2_free_mib}")
# 64 hold about as many blocks as the tables do (32768, src/rec/hosts.lisp; a block takes 2.5 KiB of PowerPC code)
if(xspe_lv2_code_mib GREATER 64)
    set(xspe_lv2_code_mib 64)
endif()
if(xspe_lv2_code_mib LESS 4)
    if(NOT XSPE_MACHINE_INTERP)
        message(FATAL_ERROR "XSPE_PLATFORM=lv2: ${xspe_lv2_code_mib} MiB are left for the recompiler's code, and it needs 4: "
            "${XSPE_LV2_RAM_MIB} (XSPE_LV2_RAM_MIB) less the machine's ${xspe_lv2_mib} (XSPE_MACHINE_MEM_PARTS), the kit's "
            "${xspe_lv2_kit_mib} and ${xspe_lv2_free_mib} to stay free")
    endif()
    set(xspe_lv2_code_mib 4)
endif()
