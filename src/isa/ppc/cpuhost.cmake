# SPDX-License-Identifier: GPL-3.0-or-later
# PowerPC 64-bit (PPU) as the build's CPU host (src/files.cmake reads every ISA's cpuhost.cmake: an ISA with one
# is a CPU host):
#   PROCESSORS  the CMAKE_SYSTEM_PROCESSOR names (a regex) whose default host it is (cmake/hostdefault.cmake)
#   REC_FAMILY  the recompiler's host layer that writes its code (src/rec/emit<family>.lisp, gen<family>.lisp),
#               none when it has no layer yet (src/files.cmake then names what it lacks)
#   REC_ON_REQUEST  why a build has that recompiler only when it asks for it (-DXSPE_MACHINE_INTERP=OFF); without
#               this line a machine with a pair onto the host is recompiled by default (cmake/switch.cmake)
# Its calling convention is a fact of the ABI (src/core/abi.lisp, DEFABI's :host), and its register names one of
# the ISA (DEFABI-ISA).
# emitppc.lisp / genppc.lisp emit big-endian PPC64 code, whose calls are the ABI's the compiler says: ELFv1
# (16-byte descriptors, glibc's ppc64 BE) or ELFv2 (musl's, the PS3 kit's own code; xspe_ppc_elfv2 here, the switch
# ppc-elfv2). Little-endian ppc64le (its instruction words are stored in the other order) and FreeBSD's BE (not
# tried) have no host layer yet and are refused by name in src/rec/files.cmake.
set(XSPE_CPU_HOST_PROCESSORS_ppc "^(ppc64|PPC64|powerpc64|POWERPC64|ppc64le|PPC64LE|powerpc64le|POWERPC64LE)$")
set(xspe_ppc_elfv2 OFF)
if(CMAKE_C_COMPILER_LOADED AND CMAKE_SYSTEM_PROCESSOR MATCHES "${XSPE_CPU_HOST_PROCESSORS_ppc}")
    include(CheckCSourceCompiles)
    set(_xspe_ppc_saved_try_compile_type "${CMAKE_TRY_COMPILE_TARGET_TYPE}")
    set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
    check_c_source_compiles("
        #if !defined(_CALL_ELF) || _CALL_ELF != 2
        #error not ELFv2
        #endif
        int xspe_ppc_elfv2_check(void) { return 0; }
    " XSPE_PPC_ELFV2_ABI)
    if(NOT _xspe_ppc_saved_try_compile_type STREQUAL "")
        set(CMAKE_TRY_COMPILE_TARGET_TYPE "${_xspe_ppc_saved_try_compile_type}")
    else()
        unset(CMAKE_TRY_COMPILE_TARGET_TYPE)
    endif()
    if(XSPE_PPC_ELFV2_ABI)
        set(xspe_ppc_elfv2 ON)
    endif()
endif()
# (another CPU has it too, on FreeBSD as well: tests/rec/tests.cmake runs its words in src/isa/ppc's executor)
if(NOT CMAKE_SYSTEM_PROCESSOR MATCHES "^(ppc64le|PPC64LE|powerpc64le|POWERPC64LE)$" AND NOT (CMAKE_SYSTEM_NAME
        STREQUAL "FreeBSD" AND CMAKE_SYSTEM_PROCESSOR MATCHES "${XSPE_CPU_HOST_PROCESSORS_ppc}"))
    set(XSPE_CPU_HOST_REC_FAMILY_ppc ppc)
endif()
set(XSPE_CPU_HOST_REC_ON_REQUEST_ppc "a recompiled kit runs more host instructions than an interpreted one yet")
