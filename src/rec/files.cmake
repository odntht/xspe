# SPDX-License-Identifier: GPL-3.0-or-later
# The recompiler for the CPU host: the guest-neutral core, with the pair
# glue of each guest the machine recompiles (XSPE_MACHINE_REC_PAIRS,
# cmake/switch.cmake: <guest><host>m.lisp, its register map, before the
# emitter; <guest><host>.lisp, its emitters and run loops, last, after
# <guest>.lisp when the guest has glue its hosts share: mips.lisp, the
# MIPS models' glue, so no mips<host>.lisp follows it), then the machine's
# part of it when the machine has one (<machine>.lisp: the N64's, the
# PS1's: where code and memory are in its map, the step entry, its run loop),
# and a guest of the machine's own that only this host recompiles
# (<machine><host>m.lisp, its map, with the others; <machine><host>.lisp,
# its glue, last: the N64's RSP on x86-64).
# (none in a build whose guests run in their interpreters only, XSPE_MACHINE_INTERP)
set(xspe_rec_pairs)
if(NOT XSPE_MACHINE_INTERP)
    set(xspe_rec_pairs ${XSPE_MACHINE_REC_PAIRS})
endif()
if(xspe_rec_pairs)
    list(APPEND XSPE_LISP
        ${CMAKE_CURRENT_LIST_DIR}/package.lisp
        ${CMAKE_CURRENT_LIST_DIR}/regmap.lisp)
    foreach(p ${xspe_rec_pairs})
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${p}m.lisp)
            list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${p}m.lisp)
        else()
            string(REGEX REPLACE "${XSPE_HOST}$" "" guest ${p})
            xspe_rec_auto_regmap(XSPE_LISP "${CMAKE_CURRENT_BINARY_DIR}/gen/rec" "${guest}" "${XSPE_HOST}")
        endif()
    endforeach()
    # the machine's own guest on this host alone (the N64's RSP, the PS2's VU1): its map, before the emitter
    if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${XSPE_MACHINE}${XSPE_HOST}m.lisp)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${XSPE_MACHINE}${XSPE_HOST}m.lisp)
    elseif(DEFINED XSPE_REC_MACHINE_REGMAP_${XSPE_MACHINE}${XSPE_HOST})
        xspe_rec_machine_auto_regmap(XSPE_LISP "${CMAKE_CURRENT_BINARY_DIR}/gen/rec" "${XSPE_MACHINE}" "${XSPE_HOST}")
    endif()
    # the host's layer after the neutral emitter: emitx86.lisp writes x86-64 and IA-32 (with the SPU's
    # placement, place.lisp, which reads x86-64 code), emita64.lisp A64; 128-bit registers (vec.lisp) and a
    # guest's declared space (space.lisp) are host-neutral on the hosts with 128-bit registers (their host forms
    # are hooks of emitx86.lisp and emita64.lisp); gen<family>.lisp, after gen.lisp, turns a plan into the host's
    # forms
    # (the host's fact, src/isa/<host>/cpuhost.cmake: read for XSPE_HOST here, as a caller may set another
    # host than the build's, tests/rec/tests.cmake's pinned x86-64 files)
    # (on FreeBSD a PowerPC alone, as src/isa/ppc/cpuhost.cmake has it)
    if(XSPE_HOST STREQUAL "ppc" AND (CMAKE_SYSTEM_PROCESSOR MATCHES "^(ppc64le|PPC64LE|powerpc64le|POWERPC64LE)$"
            OR (CMAKE_SYSTEM_NAME STREQUAL "FreeBSD"
                AND CMAKE_SYSTEM_PROCESSOR MATCHES "${XSPE_CPU_HOST_PROCESSORS_ppc}")))
        message(FATAL_ERROR "XSPE_HOST=ppc: src/rec/emitppc.lisp stores big-endian instruction words, and its calls "
            "were run on Linux and the PS3 alone: ${CMAKE_SYSTEM_PROCESSOR} on ${CMAKE_SYSTEM_NAME} has no host layer")
    endif()
    set(xspe_rec_family ${XSPE_CPU_HOST_REC_FAMILY_${XSPE_HOST}})
    if(NOT xspe_rec_family OR NOT EXISTS ${CMAKE_CURRENT_LIST_DIR}/emit${xspe_rec_family}.lisp)
        message(FATAL_ERROR "XSPE_HOST=${XSPE_HOST}: its recompiler pairs (${xspe_rec_pairs}) need a host layer, and "
            "src/isa/${XSPE_HOST}/cpuhost.cmake names ${xspe_rec_family} (no src/rec/emit${xspe_rec_family}.lisp)")
    endif()
    list(APPEND XSPE_LISP
        ${CMAKE_CURRENT_LIST_DIR}/hosts.lisp
        ${CMAKE_CURRENT_LIST_DIR}/emit.lisp)
    if(xspe_rec_family STREQUAL "x86")
        # the forms' shorter words, proved (REC-SHORT-FORM, emitx86.lisp)
        list(APPEND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/isa/x86/shortwords.lisp)
    endif()
    list(APPEND XSPE_LISP
        ${CMAKE_CURRENT_LIST_DIR}/emit${xspe_rec_family}.lisp)
    if(xspe_rec_family STREQUAL "x86" OR xspe_rec_family STREQUAL "a64" OR xspe_rec_family STREQUAL "ppc")
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/vec.lisp ${CMAKE_CURRENT_LIST_DIR}/space.lisp)
    endif()
    list(APPEND XSPE_LISP
        ${CMAKE_CURRENT_LIST_DIR}/gen.lisp
        ${CMAKE_CURRENT_LIST_DIR}/gen${xspe_rec_family}.lisp
        ${CMAKE_CURRENT_LIST_DIR}/block.lisp
        ${CMAKE_CURRENT_LIST_DIR}/lcode.lisp
        ${CMAKE_CURRENT_LIST_DIR}/guest.lisp
        ${CMAKE_CURRENT_LIST_DIR}/devirt.lisp
        ${CMAKE_CURRENT_LIST_DIR}/idiom.lisp)
    if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/emit${xspe_rec_family}idiom.lisp)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/emit${xspe_rec_family}idiom.lisp)
    endif()
    list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/emitidiom.lisp)
    if(xspe_rec_family STREQUAL "x86")
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/place.lisp)
    endif()
    # --explore's share (explore.lisp), before the glue whose DEFINE-REC-GUEST expands it: a build with the
    # explore switch (cmake/switch.cmake)
    if(XSPE_WITH_EXPLORE)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/explore.lisp)
    endif()
    foreach(p ${xspe_rec_pairs})
        string(REGEX REPLACE "${XSPE_HOST}$" "" guest ${p})
        if(guest STREQUAL "a32")
            list(APPEND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/isel/liveness.lisp)
        endif()
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${p}.lisp)
            list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${p}.lisp)
        elseif(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${guest}.lisp)
            list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${guest}.lisp)
        else()
            xspe_rec_auto_guest(XSPE_LISP "${CMAKE_CURRENT_BINARY_DIR}/gen/rec" "${guest}" "${XSPE_HOST}")
        endif()
    endforeach()
    if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${XSPE_MACHINE}.lisp)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${XSPE_MACHINE}.lisp)
    endif()
    # and its glue, last (either <machine><host>.lisp or <guest>.lisp from XSPE_REC_MACHINE_REGMAP_<machine><host>)
    if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${XSPE_MACHINE}${XSPE_HOST}.lisp)
        list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${XSPE_MACHINE}${XSPE_HOST}.lisp)
    elseif(DEFINED XSPE_REC_MACHINE_REGMAP_${XSPE_MACHINE}${XSPE_HOST})
        string(REGEX REPLACE " .*" "" _rec_mg "${XSPE_REC_MACHINE_REGMAP_${XSPE_MACHINE}${XSPE_HOST}}")
        if(EXISTS ${CMAKE_CURRENT_LIST_DIR}/${_rec_mg}.lisp)
            list(APPEND XSPE_LISP ${CMAKE_CURRENT_LIST_DIR}/${_rec_mg}.lisp)
        endif()
    endif()
endif()

# a second host in the same kit, whose code goes to a memory of its own: XSPE_REC_SECOND its package, in place of REC,
# XSPE_REC_SECOND_LISP the recompiler's files for it, XSPE_REC_SECOND_ISA and _ISEL what they need beside the kit's own
# (cmake/kit.cmake). The machine asks for it by the name of the guest's glue there, XSPE_MACHINE_REC_SECOND (machine.cmake);
# the one host of this kind is the Cell's SPU (spurun.lisp)
set(XSPE_REC_SECOND)
set(XSPE_REC_SECOND_ISA)
set(XSPE_REC_SECOND_ISEL)
set(XSPE_REC_SECOND_LISP)
if(XSPE_MACHINE_REC_SECOND)
    if(XSPE_MACHINE_INTERP)
        message(FATAL_ERROR "XSPE_MACHINE_REC_SECOND=${XSPE_MACHINE_REC_SECOND} (src/sys/${XSPE_MACHINE_PATH}/machine.cmake) writes blocks "
            "with the recompiler, and this kit has none: XSPE_MACHINE_INTERP=${XSPE_MACHINE_INTERP}; give -DXSPE_MACHINE_INTERP=OFF")
    endif()
    set(XSPE_REC_SECOND rec-spu)
    set(XSPE_REC_SECOND_ISA ${XSPE_SPU})
    set(XSPE_REC_SECOND_ISEL ${XSPE_ISEL_CELLVEC})
    foreach(f package emitspu spuguest genspu regmap ${XSPE_MACHINE_REC_SECOND}m hosts emit spurun vec space gen spurungen ${XSPE_MACHINE_REC_SECOND})
        list(APPEND XSPE_REC_SECOND_LISP ${CMAKE_CURRENT_LIST_DIR}/${f}.lisp)
    endforeach()
endif()
