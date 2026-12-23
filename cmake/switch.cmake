# SPDX-License-Identifier: GPL-3.0-or-later
# switch.cmake: the build's switches, functionality decided at build time
# (docs/design.md, "Build switches"). Included by src/files.cmake right after
# the machine's machine.cmake.
#
# A switch is declared once, here, with xspe_switch:
#
#   xspe_switch(<name> VAR <cmake variable> DOC <text>
#               [DEFAULT ON|OFF] [HLE ON|OFF] [MLE ON|OFF] [LLE ON|OFF])
#
# and its value is, first match wins:
#
#   1. the user's: -D<variable>=ON|OFF (the cache);
#   2. the machine's: set(<variable> ON|OFF) in its machine.cmake;
#   3. the mode's preset: HLE, MLE or LLE, by XSPE_MODE;
#   4. DEFAULT (OFF when not given).
#
# The mode, XSPE_MODE, is hle, mle or lle (docs/design.md, "HLE, MLE and LLE"):
# - lle is full system emulation: the hardware modelled (XSPE_MACHINE_DEVICE_AREAS
#   are in the build), running the system's own firmware and boot chain (the
#   Switch: Hekate, Atmosphère, Horizon's kernel and system modules), cycle
#   accurate where the system needs it;
# - mle is intermediate emulation, as a traditional emulator, and must support
#   homebrew: the CPU runs the program, and the system's kernel and services
#   are answered by xspe (XSPE_MACHINE_SERVICE_AREAS are in the build; the
#   Switch: Horizon's kernel and its SwIPC services), no hardware modelled;
# - hle is hooking, as UltraHLE did, for commercial games only: known
#   functions of a game (those of its SDK) replaced by xspe's own
#   (XSPE_MACHINE_HLE_AREAS), on the services as in mle, and the transpiler
#   may skip guarantees that cost speed or skew timing while keeping
#   guest-visible results correct.
# Only the Switch is split so yet: the other machines' XSPE_MACHINE_HLE_AREAS
# still hold their system's services (their BIOS, kernels, libraries), which
# by these definitions are mle's, and move later. A machine lists the modes it
# supports in XSPE_MACHINE_MODES (the first is its default; hle when it lists
# none).
#
# The result, for CMake, is each switch's variable set to ON or OFF; for the
# Lisp, <build>/gen/build.lisp: the build as a model,
#
#   (defmodel build :family build :role :build :machine :ps1 :cpu :r3000a :mode :hle
#     :os :unix :features (:hle :interp :mips-bus))
#
# with the machine's main CPU model where its machine.cmake names one
# (XSPE_MACHINE_CPU), whose features are the switches that are on, read at transpile time with
# build-has, build-case and build-value (src/core/model.lisp). A switch puts
# code in the build or keeps it out; what a run does with it is the run's
# (threads-host: a run picks host threads or, with --deterministic, the
# deterministic scheduler).

set(XSPE_SWITCHES)

set(xspe_machine_path "${XSPE_MACHINE_PATH}")
if(NOT xspe_machine_path)
    set(xspe_machine_path "${XSPE_MACHINE}")
endif()
set(xspe_machine_id "${XSPE_MACHINE_ID}")
if(NOT xspe_machine_id)
    string(REPLACE "/" "_" xspe_machine_id "${xspe_machine_path}")
endif()

if(NOT XSPE_MACHINE_MODES)
    set(XSPE_MACHINE_MODES hle)
endif()
list(GET XSPE_MACHINE_MODES 0 xspe_default_mode)
set(XSPE_MODE ${xspe_default_mode} CACHE STRING
    "hle (hooks of a game's functions, commercial games only), mle (a traditional emulator: the system's services answered; homebrew supported) or lle (full system emulation: the hardware running the system's own firmware)")
set_property(CACHE XSPE_MODE PROPERTY STRINGS hle mle lle)
if(NOT XSPE_MODE MATCHES "^(hle|mle|lle)$")
    message(FATAL_ERROR "XSPE_MODE=${XSPE_MODE}: hle, mle or lle")
endif()
if(NOT XSPE_MODE IN_LIST XSPE_MACHINE_MODES)
    message(FATAL_ERROR "XSPE_MODE=${XSPE_MODE}: the machine ${xspe_machine_path} supports ${XSPE_MACHINE_MODES} "
        "(XSPE_MACHINE_MODES in src/sys/${xspe_machine_path}/machine.cmake); -DXSPE_MODE=${xspe_default_mode}")
endif()

# a macro, so that the switch's variable is set in the including scope
macro(xspe_switch name)
    cmake_parse_arguments(xs "" "VAR;DOC;DEFAULT;HLE;MLE;LLE" "" ${ARGN})
    if(NOT xs_VAR OR NOT xs_DOC)
        message(FATAL_ERROR "xspe_switch(${name}): VAR and DOC are required")
    endif()
    if(DEFINED CACHE{${xs_VAR}})
        # 1. the user's
        set(xs_value $CACHE{${xs_VAR}})
        set(xs_from "-D${xs_VAR}")
    elseif(DEFINED ${xs_VAR})
        # 2. the machine's
        set(xs_value ${${xs_VAR}})
        set(xs_from "src/sys/${xspe_machine_path}/machine.cmake")
    elseif(XSPE_MODE STREQUAL "hle" AND DEFINED xs_HLE)
        set(xs_value ${xs_HLE})
        set(xs_from "the hle preset")
    elseif(XSPE_MODE STREQUAL "mle" AND DEFINED xs_MLE)
        set(xs_value ${xs_MLE})
        set(xs_from "the mle preset")
    elseif(XSPE_MODE STREQUAL "lle" AND DEFINED xs_LLE)
        set(xs_value ${xs_LLE})
        set(xs_from "the lle preset")
    elseif(DEFINED xs_DEFAULT)
        set(xs_value ${xs_DEFAULT})
        set(xs_from "the default")
    else()
        set(xs_value OFF)
        set(xs_from "the default")
    endif()
    if(xs_value)
        set(${xs_VAR} ON)
    else()
        set(${xs_VAR} OFF)
    endif()
    list(APPEND XSPE_SWITCHES ${name})
    set(XSPE_SWITCH_VAR_${name} ${xs_VAR})
    set(XSPE_SWITCH_FROM_${name} "${xs_from}")
    set(XSPE_SWITCH_DOC_${name} "${xs_DOC}")
endmacro()

# The old XSPE_THREADS, read and mapped to the threads-host switch below
include(${CMAKE_CURRENT_LIST_DIR}/threads.cmake)
xspe_threads_map()

# ---- the switches ----

xspe_switch(hle VAR XSPE_HLE HLE ON MLE OFF LLE OFF
    DOC "hooks of a game's functions, commercial games only, guarantees that only cost relaxed: XSPE_MACHINE_HLE_AREAS are in the build")
xspe_switch(services VAR XSPE_SERVICES HLE ON MLE ON LLE OFF
    DOC "the system's kernel and services answered by xspe: XSPE_MACHINE_SERVICE_AREAS are in the build")
xspe_switch(devices VAR XSPE_DEVICES HLE OFF MLE OFF LLE ON
    DOC "the machine's hardware devices modelled (src/dev and the machine's bus): XSPE_MACHINE_DEVICE_AREAS are in the build")
xspe_switch(boot-direct VAR XSPE_BOOT_DIRECT
    DOC "with devices: the run starts where a boot ROM the machine does not run leaves its payload (its place, registers, clocks)")
# The machine's recompiler on the CPU host: XSPE_MACHINE_REC in its machine.cmake names the guests whose
# recompiler runs its CPU, and each one with a register map onto this host (src/rec/<guest><host>m.lisp, docs/rec.md)
# is a pair of it (cmake/recpairs.cmake). A machine with such a pair runs it by default, but where its machine.cmake
# says why it is only for a build that asks (XSPE_MACHINE_REC_ON_REQUEST_<host>, a reason: the measurement in which the
# interpreter was the faster one, or that there is none yet); one with no pair interprets, and is refused the switch off.
# A machine that has a recompiler and leaves it out of a mode says why in XSPE_MACHINE_NO_REC_WHY.
include(${CMAKE_CURRENT_LIST_DIR}/recpairs.cmake)
foreach(guest ${XSPE_MACHINE_REC})
    if(NOT guest IN_LIST XSPE_GUESTS
       AND NOT ("arm" IN_LIST XSPE_GUESTS AND guest IN_LIST XSPE_ARM_MODES))
        message(FATAL_ERROR "XSPE_MACHINE_REC names ${guest}, which is not a guest of ${xspe_machine_path} "
            "(XSPE_GUESTS: ${XSPE_GUESTS}; src/sys/${xspe_machine_path}/machine.cmake)")
    endif()
endforeach()
xspe_rec_pairs(XSPE_MACHINE_REC_PAIRS ${CMAKE_CURRENT_LIST_DIR}/../src/rec ${XSPE_HOST} "${XSPE_MACHINE_CPU}"
    ${XSPE_MACHINE_REC})
if(XSPE_MACHINE_REC_PAIRS AND NOT XSPE_MACHINE_REC_ON_REQUEST_${XSPE_HOST})
    set(xspe_interp_default OFF)
else()
    set(xspe_interp_default ON)
endif()
xspe_switch(interp VAR XSPE_MACHINE_INTERP DEFAULT ${xspe_interp_default}
    DOC "the guests run in their interpreters only: the binary needs no isel pair and no recompiler onto the CPU host")
# the PowerPC host's ABI, as its compiler says it (src/isa/ppc/cpuhost.cmake): a fact, no choice
if(DEFINED CACHE{XSPE_PPC_ELFV2})
    message(FATAL_ERROR "XSPE_PPC_ELFV2 is not given: the compiler's -mabi= says it (now: ${xspe_ppc_elfv2})")
endif()
if(XSPE_PLATFORM STREQUAL "lv2")
    # the kit's own files alone are compiled for the PS3 (cmake/lv2plat.cmake, -mabi=elfv2): cpuhost.cmake asked the
    # compiler without these flags
    set(xspe_ppc_elfv2 ON)
endif()
set(XSPE_PPC_ELFV2 ${xspe_ppc_elfv2})
xspe_switch(ppc-elfv2 VAR XSPE_PPC_ELFV2
    DOC "the PowerPC64 host's code follows version 2 of the ELF ABI: no function descriptors (src/core/abi.lisp, ppc64-elfv2)")
if(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_rec_small_default ON)
else()
    set(xspe_rec_small_default OFF)
endif()
xspe_switch(rec-small VAR XSPE_REC_SMALL DEFAULT ${xspe_rec_small_default}
    DOC "the recompiler's tables and code region for a host that gives its memory whole (LV2: cmake/lv2mem.cmake; src/rec/hosts.lisp)")
xspe_rec_spu_default(xspe_rec_spu_on "${XSPE_PLATFORM}" ${XSPE_MACHINE_INTERP} "${XSPE_MACHINE_REC_SPU}")
xspe_switch(rec-spu VAR XSPE_REC_SPU DEFAULT ${xspe_rec_spu_on}
    DOC "the recompiler also writes the code of the machine's guest that runs on one of the Cell's SPUs (XSPE_MACHINE_REC_SPU, src/rec/files.cmake)")
if(XSPE_REC_SPU)
    if(NOT XSPE_MACHINE_REC_SPU)
        set(xspe_rec_spu_why "${XSPE_MACHINE} names no guest for them (XSPE_MACHINE_REC_SPU in its machine.cmake)")
    elseif(NOT XSPE_PLATFORM STREQUAL "lv2")
        set(xspe_rec_spu_why "XSPE_PLATFORM=${XSPE_PLATFORM} has none, only lv2 does")
    elseif(XSPE_MACHINE_INTERP)
        set(xspe_rec_spu_why "this kit has no recompiler, XSPE_MACHINE_INTERP=ON (${XSPE_SWITCH_FROM_interp}): -DXSPE_MACHINE_INTERP=OFF")
    endif()
    if(xspe_rec_spu_why)
        message(FATAL_ERROR "XSPE_REC_SPU=ON (${XSPE_SWITCH_FROM_rec-spu}) writes code for the Cell's SPUs, and ${xspe_rec_spu_why}")
    endif()
    # what runs it there, and the memory for it (machine.cmake)
    set(XSPE_MACHINE_LV2_LISP ${XSPE_MACHINE_REC_SPU_LV2_LISP})
    if(XSPE_MACHINE_REC_SPU_MEM_PARTS)
        set(XSPE_MACHINE_MEM_PARTS ${XSPE_MACHINE_REC_SPU_MEM_PARTS})
    endif()
endif()
if(NOT XSPE_MACHINE_INTERP AND NOT XSPE_MACHINE_REC_PAIRS)
    if(XSPE_MACHINE_REC)
        string(REPLACE ";" " " xspe_rec_names "${XSPE_MACHINE_REC}")
        string(CONCAT xspe_rec_why "none of its recompiled guests (${xspe_rec_names}) has a register map onto it for "
            "its CPU (${XSPE_MACHINE_CPU}), src/rec/<guest>${XSPE_HOST}m.lisp and cmake/recpairs.cmake")
    elseif(XSPE_MACHINE_NO_REC_WHY)
        set(xspe_rec_why "${XSPE_MACHINE_NO_REC_WHY}")
    else()
        set(xspe_rec_why "its machine.cmake names no guest with a recompiler (XSPE_MACHINE_REC)")
    endif()
    message(FATAL_ERROR "XSPE_MACHINE_INTERP=OFF (${XSPE_SWITCH_FROM_interp}): ${XSPE_MACHINE} has no recompiler onto "
        "XSPE_HOST=${XSPE_HOST}: ${xspe_rec_why}. Its guests run in their interpreters: -DXSPE_MACHINE_INTERP=ON")
endif()
xspe_switch(cbc-native VAR XSPE_CBC_NATIVE
    DOC "the C bitcode's memory is the host's own, 64-bit addresses from 0 (the wide space at base 0): the native memory mode of an ahead-of-time image (xcc --native)")
xspe_switch(mips-bus VAR XSPE_MIPS_BUS
    DOC "the MIPS models' loads, stores and fetches go through the machine's memory map (src/isa/mips/bus.lisp)")
xspe_switch(a32-bus VAR XSPE_A32_BUS
    DOC "AArch32's loads, stores and fetches go through the machine's memory map (src/isa/arm/a32/bus.lisp)")
xspe_switch(a32-cycles VAR XSPE_A32_CYCLES HLE OFF MLE OFF LLE OFF
    DOC "AArch32's internal cycles and its branches' two more fetches are counted (src/isa/arm/a32/cycles.lisp)")
xspe_switch(m68k-bus VAR XSPE_M68K_BUS
    DOC "the 680x0's reads, writes, fetches and interrupt acknowledges go through the machine's memory map (src/isa/m68k/bus.lisp)")
xspe_switch(i386-bus VAR XSPE_I386_BUS
    DOC "IA-32's loads, stores and fetches go through the machine's memory map (src/isa/x86/ia32/bus.lisp)")
xspe_switch(i386-sys VAR XSPE_I386_SYSTEM
    DOC "IA-32's system level: real-address and protected mode, segments, paging, interrupts and exceptions, the control registers and MSRs (src/isa/x86/ia32/sys.lisp); without it a program runs flat")
xspe_switch(hexagon-bus VAR XSPE_HEXAGON_BUS
    DOC "Hexagon's loads, stores and fetches go through the machine's memory map (src/isa/hexagon/bus.lisp, core's defbus)")
xspe_switch(x86-bus VAR XSPE_X86_BUS
    DOC "x86-64's loads, stores and fetches go through the machine's memory map (src/isa/x86/bus.lisp)")
xspe_switch(mem-wide VAR XSPE_MEM_WIDE
    DOC "the guest's memory is 39 bits (512 GiB), sparse: the flat 4 GiB is its first 4 GiB, and mem-read, mem-write and mem-cas take an address modulo 2^39 (src/core/mem.lisp; the C define CTIL_MEM_IN_WMEM, cmake/kit.cmake)")
xspe_switch(x86-sys VAR XSPE_X86_SYSTEM
    DOC "x86-64's 64-bit mode on the IA-32 system level: IA-32e mode, 4-level paging, the 64-bit IDT, SYSCALL (src/isa/x86/sysforms.lisp, src/isa/x86/ia32/long.lisp)")
xspe_switch(ppc-bus VAR XSPE_PPC_BUS
    DOC "the PowerPC's loads, stores and fetches go through the machine's memory map (src/isa/ppc/bus.lisp)")
xspe_switch(sh-bus VAR XSPE_SH_BUS
    DOC "SuperH's loads, stores and fetches go through the machine's memory map (src/isa/sh/bus.lisp)")
include(${CMAKE_CURRENT_LIST_DIR}/hostrow.cmake)
# the platform the binary runs on: unix (a POSIX system), dos (MS-DOS under the loader XSPE.COM,
# tools/dosload; cmake/dosplat.cmake), android (Android: the unix resolute and the android back
# ends, the kit alone compiled by the NDK's clang; cmake/android.cmake, docs/android.md) or win32 (Windows: the
# win32 resolute, the kit alone compiled by mingw-w64's gcc; cmake/win32plat.cmake), or lv2 (the PS3's GameOS: the
# lv2 resolute, the kit alone compiled freestanding for the PPU; cmake/lv2plat.cmake). DOS has no threads: a
# dos build carries the deterministic scheduler alone, whatever the machine says.
set(XSPE_PLATFORM unix CACHE STRING "the platform: unix, dos (MS-DOS, XSPE_HOST=i386; cmake/dosplat.cmake), android (cmake/android.cmake), win32 (Windows by mingw-w64; cmake/win32plat.cmake) or lv2 (the PS3's GameOS, XSPE_HOST=ppc; cmake/lv2plat.cmake)")
set_property(CACHE XSPE_PLATFORM PROPERTY STRINGS unix dos android win32 lv2)
# XSPE_KIT_RUNS: the kit is a binary of the building system, so the tests run it (not on dos, android, win32 or lv2:
# the loader under 86Box, a device, a Windows machine, or a PS3)
if(XSPE_PLATFORM STREQUAL "unix")
    set(XSPE_KIT_RUNS ON)
else()
    set(XSPE_KIT_RUNS OFF)
endif()
if(XSPE_PLATFORM STREQUAL "android")
    # the window, input and audio are the android back ends, never SDL 3's; FFmpeg is built for the building
    # system (cmake/ffmpeg.cmake), not for the device
    foreach(xspe_v XSPE_WITH_SDL3 XSPE_WITH_FFMPEG)
        if(DEFINED CACHE{${xspe_v}} AND "$CACHE{${xspe_v}}")
            message(FATAL_ERROR "XSPE_PLATFORM=android: ${xspe_v}=ON is not taken (docs/android.md): leave it out")
        endif()
        set(${xspe_v} OFF)
    endforeach()
    include(${PROJECT_SOURCE_DIR}/cmake/android.cmake)
elseif(XSPE_PLATFORM STREQUAL "dos")
    if(NOT XSPE_HOST STREQUAL "i386")
        message(FATAL_ERROR "XSPE_PLATFORM=dos needs XSPE_HOST=i386 (and an XSPE_I386_MODELS of i486 or later), not ${XSPE_HOST}")
    endif()
    if(DEFINED CACHE{XSPE_THREADS_HOST} AND "$CACHE{XSPE_THREADS_HOST}")
        message(FATAL_ERROR "XSPE_PLATFORM=dos has no host threads: -DXSPE_THREADS_HOST=OFF or leave it out")
    endif()
    set(XSPE_THREADS_HOST OFF)
elseif(XSPE_PLATFORM STREQUAL "win32")
    # the window, input and audio are the win32 resolute's hosts, never SDL 3's; FFmpeg is built for the building
    # system (cmake/ffmpeg.cmake), not for Windows
    foreach(xspe_v XSPE_WITH_SDL3 XSPE_WITH_FFMPEG XSPE_WITH_VULKAN)
        if(DEFINED CACHE{${xspe_v}} AND "$CACHE{${xspe_v}}")
            message(FATAL_ERROR "XSPE_PLATFORM=win32: ${xspe_v}=ON is not taken (cmake/win32plat.cmake): leave it out")
        endif()
        set(${xspe_v} OFF)
    endforeach()
    include(${PROJECT_SOURCE_DIR}/cmake/win32plat.cmake)
elseif(XSPE_PLATFORM STREQUAL "lv2")
    if(NOT XSPE_HOST STREQUAL "ppc")
        message(FATAL_ERROR "XSPE_PLATFORM=lv2 needs XSPE_HOST=ppc (the PS3's PPU), not ${XSPE_HOST}")
    endif()
    if(NOT XSPE_GPU STREQUAL "sw")
        message(FATAL_ERROR "XSPE_PLATFORM=lv2 needs XSPE_GPU=sw, not ${XSPE_GPU}: the RSX is no GPU host yet "
            "(docs/ps3-host.md, \"Phase 3\")")
    endif()
    if(DEFINED CACHE{XSPE_THREADS_HOST} AND "$CACHE{XSPE_THREADS_HOST}")
        message(FATAL_ERROR "XSPE_PLATFORM=lv2 has no host threads yet: -DXSPE_THREADS_HOST=OFF or leave it out")
    endif()
    set(XSPE_THREADS_HOST OFF)
elseif(NOT XSPE_PLATFORM STREQUAL "unix")
    message(FATAL_ERROR "XSPE_PLATFORM=${XSPE_PLATFORM}: unix, dos, android, win32 or lv2")
endif()
# the kit runs on Windows: a build by a Windows toolchain (WIN32), or the win32 platform's cross build
if(WIN32 OR XSPE_PLATFORM STREQUAL "win32")
    set(XSPE_ON_WINDOWS ON)
else()
    set(XSPE_ON_WINDOWS OFF)
endif()
# the level of a host row's <platform>>=<level> token (cmake/hostrow.cmake): Android's API, Windows's version
if(XSPE_PLATFORM STREQUAL "win32")
    set(xspe_platform_level ${XSPE_WIN32_LEVEL})
else()
    set(xspe_platform_level "${XSPE_ANDROID_API}")
endif()
# a machine whose guest threads need the CPU host's memory order (its machine.cmake, XSPE_MACHINE_THREADS_ORDER) has host
# threads only where the host declares that order (src/isa/<isa>/cpuhost.cmake, MEMORY_ORDER)
if(XSPE_MACHINE_THREADS_ORDER AND NOT "${XSPE_CPU_HOST_MEMORY_ORDER_${XSPE_HOST}}" STREQUAL "${XSPE_MACHINE_THREADS_ORDER}")
    if(DEFINED CACHE{XSPE_THREADS_HOST} AND "$CACHE{XSPE_THREADS_HOST}")
        message(FATAL_ERROR "XSPE_THREADS_HOST=$CACHE{XSPE_THREADS_HOST} with XSPE_MACHINE=${XSPE_MACHINE}, "
            "XSPE_MODE=${XSPE_MODE} and XSPE_HOST=${XSPE_HOST}: this machine's guest threads need a CPU host of "
            "${XSPE_MACHINE_THREADS_ORDER} memory order (x86-64), as the threads' own protocol in the machine's code is "
            "plain loads and stores, and src/isa declares none for ${XSPE_HOST}; -DXSPE_THREADS_HOST=OFF or "
            "leave it out")
    endif()
    set(XSPE_THREADS_HOST OFF)
endif()
xspe_switch(threads-host VAR XSPE_THREADS_HOST
    DOC "the kit carries host threads, one machine lock for the HLE (src/core/sched/host.lisp): a run uses them unless --deterministic")
# xspe_host_option(<VAR> <default> <doc> [COLUMNS <col>...] ROWS <row>...): a host option of the build
# (XSPE_INPUT_HOST, XSPE_AUDIO_HOST, ...), one value a build, chosen here and never at run time. Every *_HOST
# option can be declared so. A row is
#   "<name>|<platforms>|<cols>...|<what it is>"          a concrete host: the platforms it builds on (XSPE_PLATFORM,
#                                                        or <platform>:<CMAKE_SYSTEM_NAME>), comma separated
#   "<name>|=<cand>,<cand>...|<cols>...|<what it is>"   a generic name, an alias: the first candidate, in the order
#                                                        of preference, that builds here and is available
# The platform tokens (cmake/hostrow.cmake) also take android>=<API level>, android+root and android+app, joined
# (android>=26+app), and win32>=<Windows version> (win32>=500); a refusal names what the row needs.
# with one field for each of COLUMNS (none when COLUMNS is not given): <VAR>_<COL>_<name> is the field of each
# row, <VAR>_<COL> the field of the concrete host built.
# A concrete host is available unless the caller set XSPE_HOST_AVAIL_<VAR>_<name> OFF before (its library or
# header missing, say). The result: <VAR>_IS, the concrete host built; <VAR>_NAMES, the names; configure says
# what an alias resolved to. A host that cannot build here is refused, never swapped.
function(xspe_host_option var default doc)
    cmake_parse_arguments(ho "" "" "COLUMNS;ROWS" ${ARGN})
    set(names)
    foreach(row ${ho_ROWS})
        string(REPLACE "|" ";" row "${row}")
        list(GET row 0 name)
        list(GET row 1 plats)
        list(APPEND names ${name})
        set(ci 2)
        foreach(col ${ho_COLUMNS})
            list(GET row ${ci} col_${col}_${name})
            set(${var}_${col}_${name} ${col_${col}_${name}} PARENT_SCOPE)
            math(EXPR ci "${ci} + 1")
        endforeach()
        set(kind_${name} concrete)
        if(plats MATCHES "^=")
            string(SUBSTRING "${plats}" 1 -1 plats)
            set(kind_${name} alias)
        endif()
        string(REPLACE "," ";" list_${name} "${plats}")
    endforeach()
    string(REPLACE ";" ", " shown "${names}")
    set(${var} ${default} CACHE STRING "${doc}: ${shown}")
    set_property(CACHE ${var} PROPERTY STRINGS ${names})
    set(want ${${var}})
    if(NOT want IN_LIST names)
        message(FATAL_ERROR "${var}=${want}: one of ${shown}")
    endif()
    # a concrete host builds here when a platform of its row is this one and nothing said it is missing
    foreach(n ${names})
        set(ok_${n} OFF)
        set(why_${n} "")
        if(kind_${n} STREQUAL "concrete")
            # the row's tokens (cmake/hostrow.cmake): a platform, a system, an Android API level or a Windows
            # version, rooted or an app
            xspe_host_row_ok("${list_${n}}" "${XSPE_PLATFORM}" "${CMAKE_SYSTEM_NAME}" "${xspe_platform_level}"
                "${XSPE_ANDROID_ROOTED}" ok_${n} why_${n})
            if(DEFINED XSPE_HOST_AVAIL_${var}_${n} AND NOT XSPE_HOST_AVAIL_${var}_${n})
                # XSPE_HOST_WHY_<var>_<name>: what it needs, named in the refusal where its platform is this one
                if(ok_${n} AND DEFINED XSPE_HOST_WHY_${var}_${n})
                    set(why_${n} "${XSPE_HOST_WHY_${var}_${n}}")
                endif()
                set(ok_${n} OFF)
            endif()
        endif()
    endforeach()
    if(kind_${want} STREQUAL "alias")
        set(is "")
        foreach(c ${list_${want}})
            if(NOT is AND ok_${c})
                set(is ${c})
            endif()
        endforeach()
        if(NOT is)
            set(whys "")
            foreach(c ${list_${want}})
                if(NOT why_${c} STREQUAL "")
                    list(APPEND whys "${c} needs ${why_${c}}")
                endif()
            endforeach()
            string(REPLACE ";" ", " whys "${whys}")
            message(FATAL_ERROR "${var}=${want}: none of its hosts (${list_${want}}) builds here (${XSPE_PLATFORM}, "
                "${CMAKE_SYSTEM_NAME}) ${whys}")
        endif()
        message(STATUS "${var}=${want} resolves to ${is}")
    else()
        if(NOT ok_${want} AND NOT why_${want} STREQUAL "")
            message(FATAL_ERROR "${var}=${want} needs ${why_${want}}")
        elseif(NOT ok_${want})
            message(FATAL_ERROR "${var}=${want} does not build here (${XSPE_PLATFORM}, ${CMAKE_SYSTEM_NAME}): its "
                "platforms are ${list_${want}}, or what it needs is missing")
        endif()
        set(is ${want})
    endif()
    set(${var}_IS ${is} PARENT_SCOPE)
    foreach(col ${ho_COLUMNS})
        set(${var}_${col} ${col_${col}_${is}} PARENT_SCOPE)
    endforeach()
    set(${var}_NAMES ${names} PARENT_SCOPE)
endfunction()
# The network host (docs/run.md, "Network"; docs/vnet.md): the back end under the network state's host sockets
# (src/lib/nethost.lisp), for --net lan and host, one a build. none: no host network (a run has loop and off alone).
# sockets: the console's sockets as host BSD sockets, non-blocking, polled by poll(2) on the machine's tick
# (tools/ctil/resolute/unix/net.c). wsapoll: the same on Winsock, WSAPoll (win32/net.c). The others are declared rows,
# refused until written: io_uring_raw (Linux: the sockets' polls as POLL_ADD on the rings, by the raw system calls
# io_uring_setup and io_uring_enter, a stable interface; unix/netpoll.h), raw (the
# console's L2 frames on a TAP device, AF_PACKET or BPF, for a MAC of its own and an emulated stack), iocp (Winsock's
# I/O completion ports), rio (Registered I/O, Windows 8). io_uring: alias for io_uring_raw. auto: the
# platform's best that builds, io_uring first on Linux when the kernel allows it, IOCP on Windows. The user's
# choices of 2026-12-11. The old values ON and OFF are auto and none.
# Native (this machine: raw & lightweight first) vs non-native / CI (widest coverage per platform)
set(xspe_host_native ON)
if(DEFINED XSPE_BUILD_MODEL AND NOT XSPE_BUILD_MODEL STREQUAL "native")
    set(xspe_host_native OFF)
endif()
set(xspe_win_native ${xspe_host_native})
if(DEFINED XSPE_WINDOW_MODEL AND NOT XSPE_WINDOW_MODEL STREQUAL "native")
    set(xspe_win_native OFF)
endif()
# SDL 3 probe shared by audio, window and input hosts
find_path(XSPE_SDL3_INCLUDE SDL3/SDL.h)
find_library(XSPE_SDL3_LIBRARY SDL3)
set(xspe_have_sdl3 OFF)
if(XSPE_SDL3_INCLUDE AND XSPE_SDL3_LIBRARY AND (NOT DEFINED XSPE_WITH_SDL3 OR XSPE_WITH_SDL3))
    set(xspe_have_sdl3 ON)
endif()
if(DEFINED CACHE{XSPE_NET_HOST} AND "$CACHE{XSPE_NET_HOST}" MATCHES "^(ON|OFF|TRUE|FALSE|YES|NO|1|0)$")
    if($CACHE{XSPE_NET_HOST})
        set(xspe_net_was auto)
    else()
        set(xspe_net_was none)
    endif()
    message(STATUS "XSPE_NET_HOST=$CACHE{XSPE_NET_HOST}, a switch before: now the network host ${xspe_net_was}")
    set(XSPE_NET_HOST ${xspe_net_was} CACHE STRING "" FORCE)
endif()
# a 32-bit CPU host (i386), Android and DOS have no host network by default; DOS has no sockets
if(NOT XSPE_PLATFORM STREQUAL "unix" OR XSPE_HOST STREQUAL "i386")
    set(xspe_net_auto =none)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    if(xspe_host_native)
        set(xspe_net_auto =io_uring_raw,sockets,none)
    else()
        # CI / non-native Linux: BSD sockets cover every Linux kernel and container (even with io_uring disabled)
        set(xspe_net_auto =sockets,none)
    endif()
elseif(XSPE_ON_WINDOWS)
    set(xspe_net_auto =iocp,wsapoll,none)
else()
    set(xspe_net_auto =sockets,none)
endif()
# the kernel allows io_uring: on the native build model, this machine's kernel.io_uring_disabled (Linux 6.6) is 0
# or absent; 1 limits it to privileged users and io_uring_group, 2 to none, and a run must not need privileges.
# Another build model builds it, and its run refuses it with a message when the kernel does (the dynamic floor)
set(xspe_net_uring_kernel ON)
if((NOT DEFINED XSPE_CPU_MODEL OR XSPE_CPU_MODEL STREQUAL "native") AND EXISTS /proc/sys/kernel/io_uring_disabled)
    file(READ /proc/sys/kernel/io_uring_disabled xspe_uring_off)
    string(STRIP "${xspe_uring_off}" xspe_uring_off)
    if(NOT xspe_uring_off STREQUAL "0")
        set(xspe_net_uring_kernel OFF)
        message(STATUS "XSPE_NET_HOST: this kernel's io_uring_disabled is ${xspe_uring_off}: no io_uring back end")
    endif()
endif()
# A library that pkg-config finds is usable only when a program for the target includes its header and links
# with it. In a cross build (to Solaris or illumos, say), pkg-config can find the build machine's library, or one
# of another architecture, and a host or test that used it would not compile or link. Without a C compiler (a
# script that includes this file with LANGUAGES NONE), the library is taken as found.
# xspe_lib_usable(<cache result> <header> <function> [INCLUDES <dirs>...] [LIBS <libraries or imported targets>...])
include(CheckCSourceCompiles)
include(CMakePushCheckState)
function(xspe_lib_usable result header fn)
    cmake_parse_arguments(lu "" "" "INCLUDES;LIBS" ${ARGN})
    if(NOT CMAKE_C_COMPILER_LOADED)
        set(${result} ON PARENT_SCOPE)
        return()
    endif()
    cmake_push_check_state(RESET)
    set(CMAKE_REQUIRED_QUIET ON)
    set(CMAKE_REQUIRED_INCLUDES ${lu_INCLUDES})
    set(CMAKE_REQUIRED_LIBRARIES ${lu_LIBS})
    # the system's extensions, as the sources that use these libraries define them (pipewire.c, alsa.c): their
    # headers need them under -std=c99 (locale_t in SPA's)
    check_c_source_compiles("#define _GNU_SOURCE
#define _DEFAULT_SOURCE
#define __EXTENSIONS__
#include <${header}>
int main(void) { void (*volatile p)(void) = (void (*)(void))${fn}; return p == 0; }" ${result})
    cmake_pop_check_state()
    set(${result} ${${result}} PARENT_SCOPE)
endfunction()
set(xspe_have_uring_hdr ON)
if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux" OR NOT XSPE_PLATFORM STREQUAL "unix")
    set(xspe_have_uring_hdr OFF)
elseif(CMAKE_C_COMPILER_LOADED)
    include(CheckIncludeFile)
    check_include_file(linux/io_uring.h XSPE_HAVE_LINUX_IO_URING)
    if(NOT XSPE_HAVE_LINUX_IO_URING)
        set(xspe_have_uring_hdr OFF)
    endif()
endif()
# declared, not written yet (docs/vnet.md, "Steps")
foreach(h raw iocp rio)
    set(XSPE_HOST_AVAIL_XSPE_NET_HOST_${h} OFF)
    set(XSPE_HOST_WHY_XSPE_NET_HOST_${h} "its back end, which is declared and not written yet (docs/vnet.md, \"Steps\")")
endforeach()
# io_uring is Linux's alone: on another system it is not available, and no test of it is built
if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
    foreach(k NET FILE)
        set(XSPE_HOST_AVAIL_XSPE_${k}_HOST_io_uring_raw OFF)
        set(XSPE_HOST_WHY_XSPE_${k}_HOST_io_uring_raw "Linux (io_uring is Linux only)")
    endforeach()
endif()
if(NOT xspe_have_uring_hdr)
    set(XSPE_HOST_AVAIL_XSPE_NET_HOST_io_uring_raw OFF)
    set(XSPE_HOST_WHY_XSPE_NET_HOST_io_uring_raw "<linux/io_uring.h>")
endif()
if(NOT xspe_net_uring_kernel)
    set(XSPE_HOST_AVAIL_XSPE_NET_HOST_io_uring_raw OFF)
    set(XSPE_HOST_WHY_XSPE_NET_HOST_io_uring_raw "a kernel that allows io_uring (kernel.io_uring_disabled is ${xspe_uring_off})")
endif()
xspe_host_option(XSPE_NET_HOST auto
    "the host's network under --net lan and host (the default: auto)"
    ROWS
    "none|unix,android,dos,win32,lv2|no host network: a run has --net loop and off alone"
    "sockets|unix|BSD sockets, non-blocking, polled on the machine's tick (src/hostisa/netbody.lisp)"
    "io_uring_raw|unix:Linux|the sockets' polls on io_uring's rings, by the raw system calls (src/hostisa/netbody.lisp)"
    "io_uring|=io_uring_raw|io_uring: the raw system calls"
    "raw|unix:Linux,unix:FreeBSD,unix:Darwin|the console's L2 frames on a TAP device, AF_PACKET or BPF (declared)"
    "wsapoll|unix:Windows,win32>=600|Winsock sockets, non-blocking, WSAPoll (Windows Vista) on the tick (src/hostisa/netbody.lisp)"
    "iocp|unix:Windows|Winsock with I/O completion ports (declared)"
    "rio|unix:Windows|Winsock's Registered I/O, Windows 8 and later (declared)"
    "auto|${xspe_net_auto}|the platform's best that builds")
if(XSPE_NET_HOST_IS STREQUAL "none")
    set(xspe_net_on OFF)
else()
    set(xspe_net_on ON)
endif()
xspe_switch(net-host VAR XSPE_NET_HOST_ON DEFAULT ${xspe_net_on}
    DOC "the host's network is in the build (XSPE_NET_HOST not none): --net lan and --net host open host sockets (src/lib/nethost.lisp); without it a run has loop and off alone")
# The file host (docs/run.md, "The file host"): how the resolute reads a host file that the run opened (host_file_read:
# the image, the ROM, the ELF), one form a build (tools/ctil/resolute/unix/filerd.h, win32/filerd.h). pread: one
# pread(2) a piece, or ReadFile at an offset on Windows. mmap: the file mapped at its first read (mmap(2), or
# CreateFileMapping on Windows), each read a copy from the map. io_uring_raw: the pieces of a read as IORING_OP_READ
# (Linux 5.6), one io_uring_enter for all of them, by the raw system calls (unix/uring.h, shared with the network's
# poll). iocp: the image opened overlapped on Windows, its pieces issued together
# and their completions taken from one I/O completion port. int21: DOS's own reads (dos/dos.c). io_uring:
# alias for io_uring_raw. auto: io_uring when the kernel allows it on native Linux, mmap on CI/non-native
# Linux, iocp on Windows, mmap elsewhere, DOS's int21, the PS3's lv2_fs.
if(NOT xspe_net_uring_kernel)
    set(XSPE_HOST_AVAIL_XSPE_FILE_HOST_io_uring_raw OFF)
    set(XSPE_HOST_WHY_XSPE_FILE_HOST_io_uring_raw "a kernel that allows io_uring (kernel.io_uring_disabled is ${xspe_uring_off})")
endif()
if(NOT xspe_have_uring_hdr)
    set(XSPE_HOST_AVAIL_XSPE_FILE_HOST_io_uring_raw OFF)
    set(XSPE_HOST_WHY_XSPE_FILE_HOST_io_uring_raw "<linux/io_uring.h>")
endif()
if(XSPE_PLATFORM STREQUAL "win32")
    set(xspe_file_auto =iocp,pread)
elseif(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_file_auto =lv2_fs)
elseif(xspe_host_native)
    set(xspe_file_auto =io_uring_raw,iocp,mmap,pread,int21)
else()
    # CI / non-native Linux: mmap covers every kernel and container (even with io_uring disabled)
    set(xspe_file_auto =iocp,mmap,pread,int21)
endif()
xspe_host_option(XSPE_FILE_HOST auto
    "how a host file that the run opened is read (the default: auto)"
    ROWS
    "pread|unix,android,win32|pread(2) a piece, or ReadFile at an offset on Windows (filerd.h: on Windows 98 SetFilePointer then ReadFile under one lock, win9x.h)"
    "mmap|unix,android|the file mapped at its first read, each read a copy (mmap(2), or CreateFileMapping on Windows)"
    "io_uring_raw|unix:Linux|a read's pieces as IORING_OP_READ, one io_uring_enter, by the raw system calls (unix/uring.h)"
    "io_uring|=io_uring_raw|io_uring: the raw system calls"
    "iocp|unix:Windows,win32>=600|the image overlapped, its pieces issued together, completions from one I/O completion port (GetQueuedCompletionStatusEx: Windows Vista)"
    "int21|dos|DOS's own reads (dos/dos.c)"
    "lv2_fs|lv2|LV2's file system calls, sys_fs_lseek and sys_fs_read (lv2/lv2.c)"
    "auto|${xspe_file_auto}|the platform's best that builds")
# The audio host (docs/audio.md, "Hosts" and "Synth hosts"): one a build, chosen here and never at run time, as
# the GPU host is; only its code is compiled into the kit (cmake/kit.cmake, cmake/dosplat.cmake), and the
# resolute calls it with no indirection (tools/ctil/resolute/unix/pcmhost.h). The table: a value, the platforms
# it builds on (XSPE_PLATFORM, or unix:<CMAKE_SYSTEM_NAME>), how the mixer reaches the device's buffer (ring: the
# ring in guest memory, the device's buffer mapped there or read from it; store: the host keeps the ring, its
# buffers handed out a period at a time where the library or driver chooses, and the mixer stores each frame
# into the period's buffer, inline: the switch audio-store; docs/audio.md, "Copies and latency"), what it is.
# Adding a host is one row here and its files in kit.cmake or dosprog.cmake's dos_audio.
# the libraries a host links (pkg-config), looked for once; a host whose library is not here, or does not compile
# and link for the target (xspe_lib_usable), is not available. XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_<host> is ON or OFF
# for each of them, and tests/audio builds a host's tests only when it is ON
find_package(PkgConfig QUIET)
if(PKG_CONFIG_FOUND AND XSPE_PLATFORM STREQUAL "unix")
    foreach(m "ALSA;alsa" "PULSE;libpulse" "PIPEWIRE;libpipewire-0.3")
        list(GET m 0 v)
        list(GET m 1 mod)
        if(NOT TARGET PkgConfig::XSPE_PC_${v})
            pkg_check_modules(XSPE_PC_${v} QUIET IMPORTED_TARGET GLOBAL ${mod})
        endif()
    endforeach()
endif()
foreach(m "ALSA;alsa;alsa/asoundlib.h;snd_pcm_open" "PULSE;pulse;pulse/pulseaudio.h;pa_context_new"
          "PIPEWIRE;pipewire;pipewire/pipewire.h;pw_init")
    list(GET m 0 v)
    list(GET m 1 h)
    list(GET m 2 hdr)
    list(GET m 3 fn)
    if(NOT TARGET PkgConfig::XSPE_PC_${v})
        set(XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_${h} OFF)
        set(XSPE_HOST_WHY_XSPE_AUDIO_HOST_${h} "its library (pkg-config finds none)")
        continue()
    endif()
    xspe_lib_usable(XSPE_PC_${v}_USABLE ${hdr} ${fn} LIBS PkgConfig::XSPE_PC_${v})
    if(XSPE_PC_${v}_USABLE)
        set(XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_${h} ON)
        # PipeWire's pw_stream_return_buffer, which older libpipewire has not: XSPE_PW_HAS_STREAM_RETURN_BUFFER for
        # whatever links the library (pipewire.c; without it, a buffer it does not use goes back queued empty)
        if(v STREQUAL "PIPEWIRE")
            unset(XSPE_PW_HAS_STREAM_RETURN_BUFFER CACHE)
            xspe_lib_usable(XSPE_PW_HAS_STREAM_RETURN_BUFFER pipewire/stream.h pw_stream_return_buffer
                LIBS PkgConfig::XSPE_PC_PIPEWIRE)
            if(XSPE_PW_HAS_STREAM_RETURN_BUFFER)
                set_property(TARGET PkgConfig::XSPE_PC_PIPEWIRE APPEND PROPERTY INTERFACE_COMPILE_DEFINITIONS
                    XSPE_PW_HAS_STREAM_RETURN_BUFFER=1)
            else()
                message(STATUS "PipeWire ${XSPE_PC_PIPEWIRE_VERSION} has no pw_stream_return_buffer: pipewire.c "
                    "gives a buffer it does not use back queued empty (pw_stream_queue_buffer)")
            endif()
        endif()
    else()
        set(XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_${h} OFF)
        set(XSPE_HOST_WHY_XSPE_AUDIO_HOST_${h}
            "its library that compiles and links for this target (pkg-config finds one that does not)")
    endif()
endforeach()
if(NOT WIN32 AND XSPE_PLATFORM STREQUAL "unix")
    if(CMAKE_C_COMPILER_LOADED)
        include(CheckIncludeFile)
        check_include_file(sys/soundcard.h XSPE_HAVE_OSS)
    else()
        set(XSPE_HAVE_OSS ON)
    endif()
    if(NOT XSPE_HAVE_OSS)
        set(XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_oss OFF)
        set(XSPE_HOST_WHY_XSPE_AUDIO_HOST_oss "<sys/soundcard.h>")
    endif()
endif()
if(NOT xspe_have_sdl3)
    set(XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_sdl3 OFF)
    set(XSPE_HOST_WHY_XSPE_AUDIO_HOST_sdl3 "SDL 3 (XSPE_WITH_SDL3, SDL3/SDL.h)")
endif()
if(CMAKE_C_COMPILER_ID STREQUAL "XCC" OR XSPE_KIT_CC STREQUAL "xcc")
    foreach(xspe_ah sdl3 alsa pulse pipewire)
        set(XSPE_HOST_AVAIL_XSPE_AUDIO_HOST_${xspe_ah} OFF)
        set(XSPE_HOST_WHY_XSPE_AUDIO_HOST_${xspe_ah} "a system audio library (not available with xcc; use tinyalsa, oss, or none)")
    endforeach()
endif()
# auto (the default): raw/lightweight first on native builds, widest coverage on CI/non-native builds, falling back to none;
# pcm stays as an alias (on DOS it is the concrete runtime-detected Sound Blaster / GUS host).
if(XSPE_PLATFORM STREQUAL "dos")
    set(xspe_pcm_plats dos)
    set(xspe_audio_auto =pcm,none)
elseif(XSPE_PLATFORM STREQUAL "android")
    set(xspe_pcm_plats =aaudio,opensles,tinyalsa,none)
    set(xspe_audio_auto =aaudio,opensles,tinyalsa,none)
elseif(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_pcm_plats =lv2_audio,none)
    set(xspe_audio_auto =lv2_audio,none)
elseif(CMAKE_SYSTEM_NAME MATCHES "^(FreeBSD|DragonFly)$")
    set(xspe_pcm_plats =oss,pipewire,pulse,alsa,sdl3,none)
    if(xspe_host_native)
        set(xspe_audio_auto =oss,pipewire,pulse,alsa,sdl3,none)
    else()
        set(xspe_audio_auto =oss,sdl3,pipewire,pulse,alsa,none)
    endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "NetBSD")
    set(xspe_pcm_plats =oss,pulse,sdl3,none)
    if(xspe_host_native)
        set(xspe_audio_auto =oss,pulse,sdl3,none)
    else()
        set(xspe_audio_auto =sdl3,oss,pulse,none)
    endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "OpenBSD")
    set(xspe_pcm_plats =pulse,sdl3,none)
    if(xspe_host_native)
        set(xspe_audio_auto =pulse,sdl3,none)
    else()
        set(xspe_audio_auto =sdl3,pulse,none)
    endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(xspe_pcm_plats =pipewire,pulse,alsa,tinyalsa,oss,sdl3,none)
    if(xspe_host_native)
        set(xspe_audio_auto =pipewire,alsa,tinyalsa,pulse,oss,sdl3,none)
    else()
        # CI / non-native Linux: SDL 3 covers PipeWire, PulseAudio, ALSA and OSS dynamically at run time
        set(xspe_audio_auto =sdl3,pipewire,pulse,alsa,tinyalsa,none)
    endif()
elseif(XSPE_PLATFORM STREQUAL "win32")
    set(xspe_pcm_plats =none)
    set(xspe_audio_auto =none)
elseif(WIN32)
    set(xspe_pcm_plats =sdl3,asio,none)
    set(xspe_audio_auto =sdl3,asio,none)
else()
    set(xspe_pcm_plats =sdl3,none)
    set(xspe_audio_auto =sdl3,none)
endif()
xspe_host_option(XSPE_AUDIO_HOST auto "the audio host (the default: auto)" COLUMNS KEEPS ROWS
    "auto|${xspe_audio_auto}|ring|the platform's best audio host that builds (raw/lightweight first on native builds, widest coverage on CI/non-native, else none)"
    "pcm|${xspe_pcm_plats}|ring|the platform's PCM host (FreeBSD and DragonFly oss, Linux pipewire/pulse/alsa/tinyalsa, else sdl3/none, on DOS Sound Blaster or GUS, on Android aaudio/opensles/tinyalsa)"
    "android|=aaudio,opensles,tinyalsa|ring|Android's audio: aaudio (an app, API 26+), opensles (an app, API 21 to 25) or tinyalsa (rooted), the first that builds for XSPE_ANDROID_API and XSPE_ANDROID_ROOTED"
    "sb|dos|ring|a Sound Blaster alone (sbhost.c)"
    "gus|dos|ring|a Gravis UltraSound alone (gushost.c)"
    "opl2|dos|ring|an OPL2 at 388h playing the audio state as partials on its voices (src/lib/synth.lisp, synhost.c)"
    "opl3|dos|ring|an OPL3 at 388h, the same"
    "speaker|dos|ring|the PC speaker, the same"
    "sdl3|unix|ring|SDL 3's audio stream: SDL's queue and resampler, behind the OS mixer, not pacing the machine"
    "oss|unix:FreeBSD,unix:DragonFly,unix:Linux,unix:NetBSD|ring|an OSS device (sound(4)): its buffer mapped as the ring (tools/ctil/resolute/unix/oss.c)"
    "alsa|unix:Linux,unix:FreeBSD,unix:DragonFly|store|an ALSA PCM (alsa-lib, on FreeBSD through alsa-plugins' OSS bridge): mmap'd, each period stored into snd_pcm_mmap_begin's area (alsa.c)"
    "pulse|unix:Linux,unix:FreeBSD,unix:DragonFly,unix:NetBSD,unix:OpenBSD|store|a PulseAudio stream (libpulse's asynchronous API): each period stored into pa_stream_begin_write's memory (pulse.c)"
    "pipewire|unix:Linux,unix:FreeBSD,unix:DragonFly|store|a PipeWire stream (pw_stream): each period stored into a dequeued pw_buffer (pipewire.c)"
    "asio|unix:Windows|store|an ASIO driver: its double buffers the ring, the mixer storing into them in the driver's format (tools/ctil/resolute/win32/asio.c)"
    "aaudio|android>=26+app|ring|an AAudio stream, low latency and exclusive (MMAP NOIRQ where the HAL has it, API 27): its data callback reads the ring's period into AAudio's buffer (tools/ctil/resolute/android/aaudio.c)"
    "opensles|android+app|ring|an OpenSL ES buffer queue (Android 5.0 to 7.1 in an app, where AAudio is not): each period enqueued from the ring in place (android/opensles.c)"
    "tinyalsa|android+root,unix:Linux|ring|an ALSA PCM through the kernel's ioctls alone, no alsa-lib (tinyalsa's way): the hw device's buffer mapped as the ring, its position read from the mapped status page (unix/tinyalsa.c)"
    "lv2_audio|lv2|store|a stereo port of the PS3's cellAudio, 48 kHz: each period a block of the port, stored into as floats (tools/ctil/resolute/lv2/audlv2.c)"
    "none|unix,dos,android,win32,lv2|ring|no audio device: KIT_AUDIO_OUT's file alone")
foreach(xspe_ah opl2 opl3 speaker sdl3 oss alsa pulse pipewire asio aaudio opensles tinyalsa none)
    string(TOUPPER ${xspe_ah} xspe_ah_u)
    if(DEFINED CACHE{XSPE_AUDIO_${xspe_ah_u}})
        message(FATAL_ERROR "XSPE_AUDIO_${xspe_ah_u} follows XSPE_AUDIO_HOST: give -DXSPE_AUDIO_HOST=${xspe_ah}")
    endif()
    if(XSPE_AUDIO_HOST_IS STREQUAL xspe_ah)
        set(XSPE_AUDIO_${xspe_ah_u} ON)
    else()
        set(XSPE_AUDIO_${xspe_ah_u} OFF)
    endif()
endforeach()
if(XSPE_AUDIO_HOST_IS MATCHES "^(opl2|opl3|speaker)$")
    set(XSPE_AUDIO_SYNTH ON)
else()
    set(XSPE_AUDIO_SYNTH OFF)
endif()
xspe_switch(audio-synth VAR XSPE_AUDIO_SYNTH
    DOC "the audio host is a sound chip (XSPE_AUDIO_HOST=opl2, opl3 or speaker): the audio state as partials on its voices (src/lib/synth.lisp)")
xspe_switch(audio-opl2 VAR XSPE_AUDIO_OPL2 DOC "the audio host is an OPL2 at 388h (XSPE_AUDIO_HOST=opl2)")
xspe_switch(audio-opl3 VAR XSPE_AUDIO_OPL3 DOC "the audio host is an OPL3 at 388h (XSPE_AUDIO_HOST=opl3)")
xspe_switch(audio-speaker VAR XSPE_AUDIO_SPEAKER DOC "the audio host is the PC speaker (XSPE_AUDIO_HOST=speaker)")
xspe_switch(audio-sdl3 VAR XSPE_AUDIO_SDL3 DOC "the audio host is SDL 3's stream (XSPE_AUDIO_HOST=sdl3)")
xspe_switch(audio-oss VAR XSPE_AUDIO_OSS DOC "the audio host is an OSS device, its buffer the ring (XSPE_AUDIO_HOST=oss)")
xspe_switch(audio-alsa VAR XSPE_AUDIO_ALSA DOC "the audio host is an ALSA PCM (XSPE_AUDIO_HOST=alsa)")
xspe_switch(audio-pulse VAR XSPE_AUDIO_PULSE DOC "the audio host is a PulseAudio stream (XSPE_AUDIO_HOST=pulse)")
xspe_switch(audio-pipewire VAR XSPE_AUDIO_PIPEWIRE DOC "the audio host is a PipeWire stream (XSPE_AUDIO_HOST=pipewire)")
xspe_switch(audio-asio VAR XSPE_AUDIO_ASIO DOC "the audio host is an ASIO driver, its buffers the ring (XSPE_AUDIO_HOST=asio, Windows)")
xspe_switch(audio-aaudio VAR XSPE_AUDIO_AAUDIO DOC "the audio host is an AAudio stream (XSPE_AUDIO_HOST=aaudio, Android 8.0 apps)")
xspe_switch(audio-opensles VAR XSPE_AUDIO_OPENSLES DOC "the audio host is an OpenSL ES buffer queue (XSPE_AUDIO_HOST=opensles, Android 5.0 to 7.1 apps)")
xspe_switch(audio-tinyalsa VAR XSPE_AUDIO_TINYALSA DOC "the audio host is an ALSA PCM on the kernel's ioctls (XSPE_AUDIO_HOST=tinyalsa: rooted Android, Linux)")
xspe_switch(audio-none VAR XSPE_AUDIO_NONE DOC "the build has no audio host (XSPE_AUDIO_HOST=none)")
# The media host (docs/media.md, "Back ends"): the back end of the abstract media state (src/lib/media.lisp,
# tools/ctil/resolute/media), the decoders of every codec the machines' HLE use. One a build, chosen here and
# never at run time; only its file is compiled into the kit (unix/media.c includes it, CTIL_MEDIA_<HOST>) and its
# libraries linked (cmake/kit.cmake). none: every open answers HOST-MEDIA-UNBUILT, nothing of a codec library is
# built. Adding a back end (a raw video engine's command stream, VA-API, a solver's decoders) is one row here
# and its file.
# XSPE_WITH_FFMPEG, its name before: kept one cycle as a deprecated alias that sets XSPE_MEDIA_HOST
if(DEFINED CACHE{XSPE_WITH_FFMPEG})
    if(XSPE_WITH_FFMPEG)
        set(xspe_media_from_old ffmpeg)
    else()
        set(xspe_media_from_old none)
    endif()
    message(DEPRECATION "XSPE_WITH_FFMPEG is deprecated: it is XSPE_MEDIA_HOST=${xspe_media_from_old} now "
        "(-DXSPE_MEDIA_HOST=ffmpeg or none); the old name goes after this cycle")
    set(XSPE_MEDIA_HOST ${xspe_media_from_old} CACHE STRING "the media host" FORCE)
    unset(XSPE_WITH_FFMPEG CACHE)
endif()
# FFmpeg is built from source for the machine the build runs on (cmake/ffmpeg.cmake): not on a cross build, an
# IA-32 host (no 32-bit FFmpeg there), MS-DOS, Android, with xcc (no system C library), or without sh and make.
find_program(XSPE_FFMPEG_SH NAMES sh bash)
find_program(XSPE_FFMPEG_MAKE NAMES gmake make)
mark_as_advanced(XSPE_FFMPEG_SH XSPE_FFMPEG_MAKE)
if(CMAKE_C_COMPILER_ID STREQUAL "XCC" OR XSPE_KIT_CC STREQUAL "xcc")
    set(XSPE_HOST_AVAIL_XSPE_MEDIA_HOST_ffmpeg OFF)
    set(XSPE_HOST_WHY_XSPE_MEDIA_HOST_ffmpeg "a system C library (not available with xcc; use none or i915)")
elseif(CMAKE_CROSSCOMPILING OR XSPE_HOST STREQUAL "i386" OR NOT XSPE_PLATFORM STREQUAL "unix")
    set(XSPE_HOST_AVAIL_XSPE_MEDIA_HOST_ffmpeg OFF)
    set(XSPE_HOST_WHY_XSPE_MEDIA_HOST_ffmpeg "a native non-i386 unix build")
elseif(NOT XSPE_FFMPEG_SH OR NOT XSPE_FFMPEG_MAKE)
    set(XSPE_HOST_AVAIL_XSPE_MEDIA_HOST_ffmpeg OFF)
    set(XSPE_HOST_WHY_XSPE_MEDIA_HOST_ffmpeg "a POSIX shell (sh) and GNU make (gmake/make)")
endif()
# auto: native HW MGFX (i915 when building for an i915 GPU) -> pure-Lisp lisp (none on MS-DOS) -> none;
# ffmpeg is kept strictly as explicit opt-in (-DXSPE_MEDIA_HOST=ffmpeg) for performance/oracle comparisons.
if(XSPE_PLATFORM STREQUAL "dos")
    set(xspe_media_auto =none)
elseif(XSPE_GPU STREQUAL "i915" AND XSPE_PLATFORM STREQUAL "unix")
    set(xspe_media_auto =i915,lisp,none)
else()
    set(xspe_media_auto =lisp,none)
endif()
xspe_host_option(XSPE_MEDIA_HOST auto
    "the media host (the default: auto, i915 on Intel GPU else pure-Lisp lisp, ffmpeg is explicit opt-in)"
    ROWS
    "auto|${xspe_media_auto}|the platform's default media host (i915 when building for an i915 GPU, else pure-Lisp lisp, none on DOS, never ffmpeg)"
    "lisp|unix,dos,android,win32,lv2|pure static Lisp decoders (JPEG/MJPEG, MP3, YUV->RGB), no external library (src/lib/media/, docs/media.md)"
    "ffmpeg|unix|FFmpeg's libavcodec decoders and libswscale's conversions, built from cpmfile.json's release (media/medffm.c, cmake/ffmpeg.cmake, explicit opt-in for oracle/benchmarking)"
    "i915|unix|H.264 and JPEG on the Intel GPU's video engine (MFX), command streams of our own, no library, every other codec answering HOST-MEDIA-UNBUILT (media/medmfx.c, docs/media.md)"
    "none|unix,dos,android,win32,lv2|no decoder: every open answers HOST-MEDIA-UNBUILT (media/media.c's own, or the dos resolute's)")
foreach(xspe_mh ${XSPE_MEDIA_HOST_NAMES})
    string(TOUPPER ${xspe_mh} xspe_mh_u)
    if(XSPE_MEDIA_HOST_IS STREQUAL xspe_mh)
        set(XSPE_MEDIA_${xspe_mh_u} ON)
    else()
        set(XSPE_MEDIA_${xspe_mh_u} OFF)
    endif()
endforeach()
xspe_switch(media-lisp VAR XSPE_MEDIA_LISP
    DOC "the media host is the pure-Lisp codec back end (XSPE_MEDIA_HOST=lisp, src/lib/media/)")
# pictures decoded straight into the guest's memory for every codec, references included (docs/media.md, "Decoding
# into guest memory"): what an hle build trades for a copy; mle and lle keep intra codecs only. The default follows
# XSPE_MODE when the cache is made
if(XSPE_MODE STREQUAL "hle")
    set(xspe_unsafe_default ON)
else()
    set(xspe_unsafe_default OFF)
endif()
option(XSPE_MEDIA_UNSAFE_DECODE "decode pictures into guest memory for every codec, H.264's references included: a guest that writes over its picture buffers corrupts the decode (the default: ON for hle, OFF for mle and lle)"
    ${xspe_unsafe_default})
# an H.264 stream with several slices a picture is decoded with a thread a slice, up to this many (docs/media.md,
# "Which calls block"); never frame threads. The default: the build host's physical cores (build-specific)
cmake_host_system_information(RESULT xspe_cores QUERY NUMBER_OF_PHYSICAL_CORES)
if(NOT xspe_cores GREATER 0)
    set(xspe_cores 1)
endif()
set(XSPE_MEDIA_SLICE_THREADS ${xspe_cores} CACHE STRING
    "the most slice threads an H.264 stream with several slices a picture is decoded with, 1 for none (the default: the build host's physical cores)")
if(NOT XSPE_MEDIA_SLICE_THREADS MATCHES "^[1-9][0-9]?$")
    message(FATAL_ERROR "XSPE_MEDIA_SLICE_THREADS=${XSPE_MEDIA_SLICE_THREADS}: 1 to 99")
endif()
# the host keeps the ring (the table's store), its own row's, after pcm is resolved
if(DEFINED CACHE{XSPE_AUDIO_STORE})
    message(FATAL_ERROR "XSPE_AUDIO_STORE follows XSPE_AUDIO_HOST (its row in the table): give -DXSPE_AUDIO_HOST")
endif()
if(XSPE_AUDIO_HOST_KEEPS STREQUAL "store")
    set(XSPE_AUDIO_STORE ON)
else()
    set(XSPE_AUDIO_STORE OFF)
endif()
xspe_switch(audio-store VAR XSPE_AUDIO_STORE
    DOC "the audio host keeps the ring (XSPE_AUDIO_HOST=alsa, pulse, pipewire, asio): each period begun in the device's buffer and each frame stored there inline (src/lib/audout.lisp)")
# The pace (docs/audio.md, "Pacing"): device, a host that paces (a card, OSS, ALSA, the servers, ASIO) is waited
# for with the ring full; free, the build has no wait at all, a full ring drops the period, and a device host
# plays only when KIT_AUDIO names it: the kits the tests run, which must not run at the device's speed nor play
# on the default device. A tree with the tests (XSPE_ENABLE_TESTING) takes free by default, any other device.
if(XSPE_ENABLE_TESTING)
    set(xspe_pace_default free)
else()
    set(xspe_pace_default device)
endif()
set(XSPE_AUDIO_PACE ${xspe_pace_default} CACHE STRING
    "device (the device paces the machine) or free (no wait in the build: the tests' kits; the default with XSPE_ENABLE_TESTING)")
set_property(CACHE XSPE_AUDIO_PACE PROPERTY STRINGS device free)
if(NOT XSPE_AUDIO_PACE MATCHES "^(device|free)$")
    message(FATAL_ERROR "XSPE_AUDIO_PACE=${XSPE_AUDIO_PACE}: device or free")
endif()
if(DEFINED CACHE{XSPE_AUDIO_FREE})
    message(FATAL_ERROR "XSPE_AUDIO_FREE follows XSPE_AUDIO_PACE: give -DXSPE_AUDIO_PACE=free")
endif()
if(XSPE_AUDIO_PACE STREQUAL "free")
    set(XSPE_AUDIO_FREE ON)
else()
    set(XSPE_AUDIO_FREE OFF)
endif()
xspe_switch(audio-free VAR XSPE_AUDIO_FREE
    DOC "no wait for the audio device in the build (XSPE_AUDIO_PACE=free): a full ring drops the period; a device host plays only when KIT_AUDIO names it")
xspe_switch(a64-cas VAR XSPE_A64_CAS DEFAULT ${XSPE_THREADS_HOST}
    DOC "A64's store-exclusives are host compare-and-swaps and its LSE atomics host atomics (src/isa/arm/a64/ldst.lisp, lse.lisp): on with threads-host")
xspe_switch(ppc-cas VAR XSPE_PPC_CAS DEFAULT ${XSPE_THREADS_HOST}
    DOC "the PowerPC's store-conditionals are host compare-and-swaps (src/isa/ppc/ldst.lisp): on with threads-host")
xspe_switch(spu-cas VAR XSPE_SPU_CAS DEFAULT ${XSPE_THREADS_HOST}
    DOC "the SPU's getllar, putllc and putlluc take their line's stripe (src/isa/spu/mfc.lisp): on with threads-host")
# HLE contention weakening (src/core/lock.lisp): the uncontended path of an HLE hook runs without the machine
# lock, as its function on the console runs without entering the kernel. Only hle has it: in mle and lle the
# guest's own code does that path, and what reaches xspe is the kernel or the hardware, always under the lock.
xspe_switch(weak-locks VAR XSPE_WEAK_LOCKS HLE ${XSPE_THREADS_HOST} MLE OFF LLE OFF
    DOC "the HLE's uncontended paths run without the machine lock (weak sections, src/core/lock.lisp): on in hle with threads-host")
if(XSPE_WEAK_LOCKS AND NOT XSPE_MODE STREQUAL "hle")
    message(FATAL_ERROR "XSPE_WEAK_LOCKS=ON with XSPE_MODE=${XSPE_MODE}: only an hle build weakens the machine lock; "
        "-DXSPE_WEAK_LOCKS=OFF or leave it out")
endif()
if(XSPE_WEAK_LOCKS AND NOT XSPE_THREADS_HOST)
    message(FATAL_ERROR "XSPE_WEAK_LOCKS=ON with XSPE_THREADS_HOST=${XSPE_THREADS_HOST}: without host threads there is "
        "no machine lock to weaken; -DXSPE_WEAK_LOCKS=OFF or leave it out")
endif()
# a Debug build checks the {4:28} host map's aliasing (src/core/mem.lisp, HOST-EA); a release build has no check
if(CMAKE_BUILD_TYPE STREQUAL "Debug")
    set(xspe_alias_check ON)
else()
    set(xspe_alias_check OFF)
endif()
xspe_switch(mem-alias-check VAR XSPE_MEM_ALIAS_CHECK DEFAULT ${xspe_alias_check}
    DOC "a guest address whose bits 59:28 the {4:28} host map drops stops the program (HOST-EA): no cost when off")
# the N64's graphics microcode high-level emulated (src/sys/n64/gfx): an HLE build has it; off, the
# RSP runs every microcode (the reference its RDP commands are compared with)
xspe_switch(n64-gfx VAR XSPE_N64_GFX_HLE HLE ON MLE OFF LLE OFF
    DOC "the N64's graphics tasks of a known microcode done in HLE, not on the RSP (src/sys/n64/gfx)")
xspe_switch(n64-gfx-check VAR XSPE_N64_GFX_CHECK
    DOC "each graphics task the HLE does also runs on the RSP first; their RDP commands are compared (src/sys/n64/gfx)")
# Horizon's choices that differ by mode (the maintainer's answers of 2026-12-05): mle keeps what a
# traditional emulator guarantees, hle does what is enough for a commercial game
if(XSPE_ON_WINDOWS)
    set(xspe_shm_alias_hle OFF)
else()
    set(xspe_shm_alias_hle ON)
endif()
xspe_switch(shm-alias VAR XSPE_SHM_ALIAS HLE ${xspe_shm_alias_hle} MLE OFF LLE OFF
    DOC "a shared memory's map is a second view of its pages, with no copy (src/os/horizon/kernel/shmem.lisp); off, Map copies it in and Unmap back")
if(XSPE_ON_WINDOWS AND XSPE_SHM_ALIAS)
    message(FATAL_ERROR "XSPE_SHM_ALIAS=ON (${XSPE_SWITCH_FROM_shm-alias}): the win32 resolute does not "
        "implement 4 KiB wide memory aliasing (VirtualAlloc 64 KiB granularity); -DXSPE_SHM_ALIAS=OFF")
endif()
xspe_switch(gpu-thread VAR XSPE_GPU_THREAD HLE ON MLE OFF LLE OFF
    DOC "the Switch's GPU channels run on a GPU thread of their own (src/os/horizon/service/nvdrv.lisp); off, at a submission, a CPU syncpoint increment and the services tick")
xspe_switch(nv-short-wait VAR XSPE_NV_SHORT_WAIT HLE ON MLE OFF LLE OFF
    DOC "nvdrv's blocking syncpoint waits not reached are answered Timeout at once, counted (src/os/horizon/service/nvdrv.lisp); off, the IPC request parks until the value or the timeout")
xspe_switch(mme-alu-zero VAR XSPE_MME_ALU_ZERO HLE ON MLE OFF LLE OFF
    DOC "an MME ALU operation that does not exist gives the result 0, as ScarletNX does (src/isa/nvmme/mme-insn.lisp); off, the word is skipped and counted")
# the form of the page tables (src/core/pt.lisp, the maintainer's answers to C3): hle takes the sparse form, mle and
# lle the fine one; XSPE_PT_FORMS gives a table another form, as name=fine or name=sparse (gmmu=fine;i486=sparse)
xspe_switch(pt-sparse VAR XSPE_PT_SPARSE HLE ON MLE OFF LLE OFF
    DOC "page tables (src/core/pt.lisp) in the sparse form: an index by u32 on a fixed arena, no permission checks, no faults but a recoverable format's; off, the fine form: each level walked, each permission checked")
xspe_switch(voodoo VAR XSPE_VOODOO_GPU
    DOC "the N64 RDP's drawing goes to a 3dfx Voodoo2 (src/present/vdgfx.lisp, src/sys/n64/rdppair.lisp; the card, or the reference without one): the Voodoo in the build as a GPU host")
# the RDP's triangles on a card are close to the RDP's picture and not the same (the head of src/sys/n64/rdpgrv.lisp): hle's
# choice alone, by the rule above. An i915 draws so only when it is asked to
if("rdp" IN_LIST XSPE_GUESTS AND XSPE_GPU_DRAWS_GRV AND NOT XSPE_VOODOO_GPU AND NOT XSPE_GPU STREQUAL "i915")
    set(xspe_rdp_grv_hle ON)
else()
    set(xspe_rdp_grv_hle OFF)
endif()
xspe_switch(rdp-grv VAR XSPE_RDP_GRV HLE ${xspe_rdp_grv_hle} MLE OFF LLE OFF
    DOC "the N64 RDP's drawing goes through the host-neutral core:grv presenter (src/sys/n64/rdpgrv.lisp), an approximation; off, the RDP's own drawing, by its rules")
if(XSPE_RDP_GRV AND NOT XSPE_GPU_DRAWS_GRV)
    message(FATAL_ERROR "XSPE_RDP_GRV=ON (${XSPE_SWITCH_FROM_rdp-grv}): with XSPE_GPU=${XSPE_GPU} no GPU draws the RDP's "
        "triangles from grv graphs; amdgpu, adreno and an i915 of generation 9 do (XSPE_GPU_DRAWS_GRV, src/files.cmake). "
        "Without it the RDP's own rasteriser draws")
endif()
# the GPU host (XSPE_GPU, src/files.cmake) as a switch, so that a description tells the builds apart
# at build time; set from XSPE_GPU only
if(DEFINED CACHE{XSPE_GPU_VOODOO})
    message(FATAL_ERROR "XSPE_GPU_VOODOO follows XSPE_GPU: give -DXSPE_GPU=voodoo (or vk), not -DXSPE_GPU_VOODOO")
endif()
if(XSPE_GPU STREQUAL "voodoo")
    set(XSPE_GPU_VOODOO ON)
else()
    set(XSPE_GPU_VOODOO OFF)
endif()
xspe_switch(gpu-voodoo VAR XSPE_GPU_VOODOO
    DOC "the GPU host is a 3dfx Voodoo (XSPE_GPU=voodoo): the presenter on it (src/present/vd*.lisp)")
if(DEFINED CACHE{XSPE_GPU_SGX})
    message(FATAL_ERROR "XSPE_GPU_SGX follows XSPE_GPU: give -DXSPE_GPU=sgx, not -DXSPE_GPU_SGX")
endif()
if(XSPE_GPU STREQUAL "sgx")
    set(XSPE_GPU_SGX ON)
else()
    set(XSPE_GPU_SGX OFF)
endif()
xspe_switch(gpu-sgx VAR XSPE_GPU_SGX
    DOC "the GPU host is the Vita's SGX (XSPE_GPU=sgx): SceGxm calls planned, USSE programs covered; the USSE's memory the SGX's device memory")
if(XSPE_GPU STREQUAL "dx8")
    set(XSPE_GPU_DX8 ON)
else()
    set(XSPE_GPU_DX8 OFF)
endif()
xspe_switch(gpu-dx8 VAR XSPE_GPU_DX8
    DOC "the GPU host is Direct3D 8 (XSPE_GPU=dx8): its calls planned (src/hostisa/d3d8), made by tools/ctil/resolute/dx8")
if(XSPE_GPU STREQUAL "pica")
    set(XSPE_GPU_PICA ON)
else()
    set(XSPE_GPU_PICA OFF)
endif()
xspe_switch(gpu-pica VAR XSPE_GPU_PICA
    DOC "the GPU host is the 3DS's PICA200 (XSPE_GPU=pica): the presenter on it (src/present/pc*.lisp)")
if(DEFINED CACHE{XSPE_GPU_MTL})
    message(FATAL_ERROR "XSPE_GPU_MTL follows XSPE_GPU: give -DXSPE_GPU=mtl (or vk), not -DXSPE_GPU_MTL")
endif()
if(XSPE_GPU STREQUAL "mtl")
    set(XSPE_GPU_MTL ON)
else()
    set(XSPE_GPU_MTL OFF)
endif()
xspe_switch(gpu-mtl VAR XSPE_GPU_MTL
    DOC "the GPU host is Metal 4 (XSPE_GPU=mtl): Metal 4 + AIR, Metal presenter (src/present/mtl*.lisp)")
if(XSPE_GPU STREQUAL "dx12")
    set(XSPE_GPU_DX12 ON)
else()
    set(XSPE_GPU_DX12 OFF)
endif()
xspe_switch(gpu-dx12 VAR XSPE_GPU_DX12
    DOC "the GPU host is Direct3D 12 (XSPE_GPU=dx12): Direct3D 12 + DXIL, dedicated presenter (src/present/dx12*.lisp)")
if(XSPE_GPU STREQUAL "cuda" OR XSPE_GPU STREQUAL "vk-cuda" OR XSPE_GPU STREQUAL "vk-cuda-rop")
    set(XSPE_GPU_CUDA ON)
else()
    set(XSPE_GPU_CUDA OFF)
endif()
xspe_switch(gpu-cuda VAR XSPE_GPU_CUDA
    DOC "the compound CUDA/PTX ISA is active in the GPU host (XSPE_GPU=cuda, vk-cuda or vk-cuda-rop)")
if(XSPE_GPU STREQUAL "cuda" OR XSPE_GPU STREQUAL "vk-cuda-rop")
    set(XSPE_GPU_CUDA_ROP ON)
else()
    set(XSPE_GPU_CUDA_ROP OFF)
endif()
xspe_switch(gpu-cuda-rop VAR XSPE_GPU_CUDA_ROP
    DOC "ROPs are emulated in CUDA (XSPE_GPU=cuda or vk-cuda-rop, without SPIR-V graphics pipelines)")
if(XSPE_GPU STREQUAL "rocm" OR XSPE_GPU STREQUAL "vk-rocm")
    set(XSPE_GPU_ROCM ON)
else()
    set(XSPE_GPU_ROCM OFF)
endif()
xspe_switch(gpu-rocm VAR XSPE_GPU_ROCM
    DOC "the ROCm host is in the GPU host: RDNA code objects through the HSA runtime (XSPE_GPU=rocm or vk-rocm)")
if(XSPE_GPU STREQUAL "rocm")
    set(XSPE_GPU_ROCM_ROP ON)
else()
    set(XSPE_GPU_ROCM_ROP OFF)
endif()
xspe_switch(gpu-rocm-rop VAR XSPE_GPU_ROCM_ROP
    DOC "ROPs are emulated in compute on ROCm (XSPE_GPU=rocm, no Vulkan in the build)")
if(XSPE_GPU STREQUAL "amdgpu")
    set(XSPE_GPU_AMDGPU ON)
else()
    set(XSPE_GPU_AMDGPU OFF)
endif()
xspe_switch(gpu-amdgpu VAR XSPE_GPU_AMDGPU
    DOC "the GPU host is an AMD GPU through Linux's amdgpu driver, no Mesa, libdrm or ROCm (XSPE_GPU=amdgpu): src/isa/rdna/kmd.lisp, tools/ctil/resolute/amdgpu")
if(XSPE_GPU STREQUAL "d3dkmt_nv")
    set(XSPE_GPU_D3DKMT_NV ON)
else()
    set(XSPE_GPU_D3DKMT_NV OFF)
endif()
xspe_switch(gpu-d3dkmt-nv VAR XSPE_GPU_D3DKMT_NV
    DOC "the GPU host is direct proprietary NVIDIA D3DKMT (XSPE_GPU=d3dkmt_nv): tools/ctil/resolute/{d3dkmt,d3dkmt_nv} and src/hostisa/d3dkmt")
if(XSPE_GPU STREQUAL "nvrm")
    set(XSPE_GPU_NVRM ON)
else()
    set(XSPE_GPU_NVRM OFF)
endif()
xspe_switch(gpu-nvrm VAR XSPE_GPU_NVRM
    DOC "the GPU host is direct Linux NVIDIA RM (XSPE_GPU=nvrm): tools/ctil/resolute/nvrm and src/hostisa/nvrm")
xspe_switch(vd-hybrid VAR XSPE_VOODOO_HYBRID DEFAULT ON
    DOC "on the Voodoo: what the card cannot do, or does at a higher cost, goes to the CPU host (HYBRID, docs/gfx.md); off: FULL, only the card draws, the rest refused by name and counted")
xspe_switch(ps4-write-back VAR XSPE_PS4_WRITE_BACK
    DOC "the PS4's flipped GPU-drawn buffers are copied back to guest memory (re-tiled) at every flip: waits for the device")
xspe_switch(isel-superopt VAR XSPE_ISEL_SUPEROPT DEFAULT ON
    DOC "run the ported superoptimization engines (e-graph/fusion, SAT holes/snippet DB, STOKE MCMC) during isel plan search")
# The kit as a Compiler Explorer (tools/gui's Explore tab): --explore FILE puts the main CPU's code in FILE through
# the kit's own recompiler and writes the host code it makes (docs/run.md, "Explore"). Off by default: the kit is
# then without the guest's assembler tables and the host's disassembler, and refuses --explore with a message.
xspe_switch(explore VAR XSPE_WITH_EXPLORE DEFAULT OFF
    DOC "the kit's --explore FILE: the main CPU's assembly (or its words) through the kit's recompiler, the host code written disassembled (docs/run.md, \"Explore\"); off: --explore is refused")

# The window host (docs/window.md): the back end of the abstract window state (src/lib/window.lisp,
# tools/ctil/resolute/window), one a build, chosen here and never at run time, as the input host is; only its file
# is compiled into the kit (cmake/window.cmake) and the GPU host's device layer calls it with no indirection.
# Its rows are xspe_host_option's: concrete hosts and generic names (aliases) resolved here to the first candidate
# that builds and whose library is found. Adding a back end is one row here and its file in cmake/window.cmake.
# what the rows need: SDL 3 (probed above), XCB with MIT-SHM, Xlib with XShm (pkg-config)
find_package(PkgConfig QUIET)
if(PKG_CONFIG_FOUND AND XSPE_PLATFORM STREQUAL "unix" AND NOT WIN32)
    foreach(m "XCB;xcb" "XCB_SHM;xcb-shm" "XCB_RANDR;xcb-randr" "XCB_RENDER;xcb-render" "XCB_XINPUT;xcb-xinput"
            "XCB_PRESENT;xcb-present" "X11;x11" "X11_XCB;x11-xcb" "XEXT;xext" "XRANDR;xrandr" "XRENDER;xrender" "XI;xi")
        list(GET m 0 v)
        list(GET m 1 mod)
        if(NOT TARGET PkgConfig::XSPE_PC_${v})
            pkg_check_modules(XSPE_PC_${v} QUIET IMPORTED_TARGET GLOBAL ${mod})
        endif()
    endforeach()
endif()
set(xspe_have_xcb OFF)
if(TARGET PkgConfig::XSPE_PC_XCB AND TARGET PkgConfig::XSPE_PC_XCB_SHM AND NOT WIN32 AND NOT APPLE)
    set(xspe_have_xcb ON)
endif()
# x11_xlib is winx11.c on Xlib's own connection (XGetXCBConnection): Xlib, its XCB bridge and XCB's MIT-SHM
set(xspe_have_xlib OFF)
if(TARGET PkgConfig::XSPE_PC_X11 AND TARGET PkgConfig::XSPE_PC_X11_XCB AND xspe_have_xcb)
    set(xspe_have_xlib ON)
endif()
# x11_raw needs no library: a socket, System V shared memory (MIT-SHM)
set(xspe_have_xraw OFF)
if(XSPE_PLATFORM STREQUAL "unix" AND NOT WIN32 AND NOT APPLE)
    set(xspe_have_xraw ON)
endif()
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_sdl3 ${xspe_have_sdl3})
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_xcb ${xspe_have_xcb})
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_xlib ${xspe_have_xlib})
if(CMAKE_C_COMPILER_ID STREQUAL "XCC" OR XSPE_KIT_CC STREQUAL "xcc")
    foreach(xspe_wh sdl3 x11_xcb x11_xlib)
        set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_${xspe_wh} OFF)
        set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_${xspe_wh} "a system window library (not available with xcc; use x11_raw, x11_raw_iouring, wayland_raw, wayland_raw_iouring, wayland_lease, or none)")
    endforeach()
endif()
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_raw ${xspe_have_xraw})
# x11_raw_iouring: x11_raw's wire protocol driven by io_uring via raw Linux system calls (unix/uring.h, no liburing)
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_raw_iouring ${xspe_have_xraw})
if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_raw_iouring OFF)
    set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_x11_raw_iouring "Linux (io_uring is Linux only)")
elseif(NOT xspe_have_uring_hdr)
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_raw_iouring OFF)
    set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_x11_raw_iouring "<linux/io_uring.h>")
elseif(NOT xspe_net_uring_kernel)
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_x11_raw_iouring OFF)
    set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_x11_raw_iouring "a kernel that allows io_uring (kernel.io_uring_disabled is ${xspe_uring_off})")
endif()
# wayland_raw needs no library either: a Unix socket with SCM_RIGHTS, a memfd (or a POSIX shared memory object)
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_raw ${xspe_have_xraw})
# wayland_raw_iouring: wayland_raw's wire protocol driven by io_uring via raw Linux system calls (unix/uring.h, no liburing)
set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_raw_iouring ${xspe_have_xraw})
if(NOT CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_raw_iouring OFF)
    set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_wayland_raw_iouring "Linux (io_uring is Linux only)")
elseif(NOT xspe_have_uring_hdr)
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_raw_iouring OFF)
    set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_wayland_raw_iouring "<linux/io_uring.h>")
elseif(NOT xspe_net_uring_kernel)
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_raw_iouring OFF)
    set(XSPE_HOST_WHY_XSPE_WINDOW_HOST_wayland_raw_iouring "a kernel that allows io_uring (kernel.io_uring_disabled is ${xspe_uring_off})")
endif()
# wayland_lease: the same socket, and the kernel's DRM ioctls for the leased connector (Linux's)
if(xspe_have_xraw AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_lease ON)
else()
    set(XSPE_HOST_AVAIL_XSPE_WINDOW_HOST_wayland_lease OFF)
endif()
# auto (the default): raw/lightweight first on native builds, widest coverage (SDL 3) on CI/non-native builds,
# respecting the GPU host's window compatibility (Metal requires sdl3; wayland_raw requires a raw/sw GPU; dx12 requires win_raw).
set(xspe_gpu_wayland_ok OFF)
if(XSPE_GPU MATCHES "^(voodoo|sgx|pica|i915|amdgpu|nvrm|sw)$")
    set(xspe_gpu_wayland_ok ON)
endif()
# On Linux, probe whether Wayland is installed (libwayland-client, never linked since wayland_raw speaks the wire
# protocol directly) or active in the session so XSPE_WINDOW_HOST=auto prioritizes wayland_raw over X11 on Linux only.
set(xspe_linux_prefer_wayland OFF)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND xspe_gpu_wayland_ok)
    if(NOT DEFINED XSPE_WAYLAND_CLIENT_LIB)
        find_library(XSPE_WAYLAND_CLIENT_LIB NAMES wayland-client)
        mark_as_advanced(XSPE_WAYLAND_CLIENT_LIB)
    endif()
    if(XSPE_WAYLAND_CLIENT_LIB OR NOT "$ENV{WAYLAND_DISPLAY}" STREQUAL "")
        set(xspe_linux_prefer_wayland ON)
    endif()
endif()
if(XSPE_PLATFORM STREQUAL "dos")
    set(xspe_window_auto =none)
elseif(XSPE_PLATFORM STREQUAL "android")
    set(xspe_window_auto =android_sc,android_ndk,android_kms,android_fbdev,none)
elseif(XSPE_GPU STREQUAL "mtl" OR APPLE)
    set(xspe_window_auto =sdl3,none)
elseif(XSPE_PLATFORM STREQUAL "win32")
    set(xspe_window_auto =win_gdi,none)
elseif(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_window_auto =lv2_rsx,none)
elseif(WIN32)
    if(XSPE_GPU STREQUAL "dx12")
        set(xspe_window_auto =win_raw,sdl3,none)
    else()
        set(xspe_window_auto =sdl3,win_raw,none)
    endif()
elseif(xspe_win_native)
    # Native Unix (Linux, FreeBSD, ...): raw wire protocol first (zero Xlib/XCB/SDL3 overhead);
    # on Linux with a compatible raw/sw GPU and Wayland present (or any pure Wayland session), wayland_raw first.
    if(xspe_linux_prefer_wayland
            OR (xspe_gpu_wayland_ok AND NOT "$ENV{WAYLAND_DISPLAY}" STREQUAL "" AND "$ENV{DISPLAY}" STREQUAL ""))
        set(xspe_window_auto =wayland_raw,x11_raw,x11_xcb,x11_xlib,sdl3,none)
    elseif(xspe_gpu_wayland_ok)
        set(xspe_window_auto =x11_raw,x11_xcb,x11_xlib,wayland_raw,sdl3,none)
    else()
        # Vulkan presenter (present.c) currently creates a WSI swapchain (win_vk_surface): prefer WSI-capable X11 hosts
        # (x11_xcb, x11_xlib, sdl3) ahead of x11_raw (which has no WSI surface yet).
        set(xspe_window_auto =x11_xcb,x11_xlib,sdl3,x11_raw,none)
    endif()
else()
    # CI / non-native Unix: SDL 3 covers X11, Wayland, KMSDRM and WSI dynamically at run time; fall back cleanly if absent
    if(xspe_linux_prefer_wayland)
        set(xspe_window_auto =sdl3,wayland_raw,x11_raw,x11_xcb,x11_xlib,none)
    elseif(xspe_gpu_wayland_ok)
        set(xspe_window_auto =sdl3,x11_raw,x11_xcb,x11_xlib,wayland_raw,none)
    else()
        set(xspe_window_auto =sdl3,x11_xcb,x11_xlib,x11_raw,none)
    endif()
endif()
xspe_host_option(XSPE_WINDOW_HOST auto
    "the window host (the default: auto, raw/lightweight first on native builds, widest coverage on CI/non-native)"
    ROWS
    "auto|${xspe_window_auto}|the platform's best window host that builds for this GPU host"
    "sdl3|unix|SDL 3's window: its Vulkan surface, a streaming texture for a picture in memory (window/winsdl.c)"
    "x11_xcb|unix|an X11 window through XCB: VK_KHR_xcb_surface, MIT-SHM for a picture in memory (window/winx11.c)"
    "x11_xlib|unix|an X11 window on Xlib's connection, XCB's paths through XGetXCBConnection: VK_KHR_xlib_surface, MIT-SHM and Present as x11_xcb (window/winxlib.c)"
    "x11_raw|unix|an X11 window, the wire protocol spoken by us (no Xlib, no XCB): our own request ring and receive buffer, MIT-SHM + Present, DRI3 for a GPU host's dma-bufs (no WSI) (window/winxraw.c)"
    "x11_raw_iouring|unix:Linux|an X11 window, the wire protocol spoken by us on io_uring by raw Linux system calls (no liburing, no Xlib, no XCB): our own request ring and receive buffer, MIT-SHM + Present, DRI3 for a GPU host's dma-bufs (no WSI) (window/winxraw.c, unix/uring.h)"
    "wayland_raw|unix|a Wayland xdg_toplevel, the wire protocol spoken by us (no libwayland): wl_shm buffers for a picture in memory, wp_viewporter to scale, wp_presentation's stamps, no dma-buf yet, no WSI (window/winwlraw.c)"
    "wayland_raw_iouring|unix:Linux|a Wayland xdg_toplevel, the wire protocol spoken by us on io_uring by raw Linux system calls (no liburing, no libwayland): wl_shm/dmabuf pictures, wp_viewporter, wp_presentation, syncobj eventfd on the ring, no WSI (window/winwlraw.c, unix/uring.h)"
    "wayland_lease|unix|a connector that the Wayland compositor leases to us (wp_drm_lease_device_v1: one it does not show its desktop on), full screen through atomic KMS on the lease's fd, as android_kms: dumb buffers as pictures and scanout buffers, the flip event read in the pump, never a card opened, nothing of the session's outputs touched (window/winlease.c)"
    "win_raw|unix:Windows|a Win32 window on a pump thread of its own: VK_KHR_win32_surface, a DIB section for a picture in memory (window/winwin.c)"
    "win_gdi|unix:Windows,win32|a Win32 window drawn by the GDI alone, Windows 95's calls: a DIB section for a picture in memory, StretchBlt, no Vulkan, no compositor's wait (window/winwin.c, CTIL_WINDOW_GDI)"
    "android_sc|android>=29+app|the app's window with a child ASurfaceControl: AHardwareBuffers as scanout buffers (a raw GPU's dma-bufs), each show a transaction paced by AChoreographer (window/winand.c)"
    "android_ndk|android+app|the app's ANativeWindow: a picture locked in the window's own buffer, VK_KHR_android_surface (window/winand.c)"
    "android_kms|android>=21+root|the display through atomic KMS, SurfaceFlinger stopped: dumb buffers as pictures and scanout buffers, non-blocking commits, the flip event read in the pump (window/winkms.c)"
    "android_fbdev|android+root|the display's framebuffer, /dev/graphics/fb0, mapped, two pages panned (window/winkms.c)"
    "lv2_rsx|lv2|the PS3's TV through LV2's sys_rsx calls and the RSX's own commands, no firmware module for the RSX: pictures in memory, scaled by the RSX (window/winlv2.c, window/lv2rsx.c)"
    "none|unix,dos,android,win32,lv2|no window system: offscreen (--headless, --shot, --dump-frames), or the platform's direct display (MS-DOS: VESA)"
    "sdl|=sdl3|SDL's window: the newest SDL there is"
    "x11|=x11_raw,x11_xcb,x11_xlib|an X11 window: our own wire protocol, else XCB, else Xlib"
    "wayland|=wayland_raw|a Wayland window: our own wire protocol"
    "win|=win_raw,win_gdi|a Win32 window: with Vulkan, else the GDI's alone (Windows 98)"
    "android|=android_sc,android_ndk,android_kms,android_fbdev|Android's display: in an app its window (SurfaceControl from API 29), rooted the display itself (KMS, else the framebuffer)")
if(XSPE_WINDOW_HOST_IS MATCHES "^(x11_|win_)" AND XSPE_GPU STREQUAL "mtl")
    message(FATAL_ERROR "XSPE_WINDOW_HOST=${XSPE_WINDOW_HOST} with XSPE_GPU=mtl: Metal's layer comes from SDL 3's window "
        "(-DXSPE_WINDOW_HOST=sdl)")
endif()
# wayland_raw shows a picture in memory alone: no WSI (VK_KHR_wayland_surface wants libwayland-client's objects),
# no linux-dmabuf yet (docs/window.md, "wayland_raw"). The raw GPU hosts and sw store their picture in its buffer
# wayland_lease is a display of our own, as android_kms: a picture, or a raw GPU host's scanout buffers; no WSI
if(XSPE_WINDOW_HOST_IS STREQUAL "wayland_lease" AND NOT XSPE_GPU MATCHES "^(voodoo|sgx|pica|i915|amdgpu|nvrm|sw)$")
    message(FATAL_ERROR "XSPE_WINDOW_HOST=wayland_lease with XSPE_GPU=${XSPE_GPU}: a leased connector has no Vulkan "
        "surface (it is driven by atomic KMS): a raw GPU host (-DXSPE_GPU=amdgpu, i915, nvrm, sw), or another window host")
endif()
if(XSPE_WINDOW_HOST_IS MATCHES "^wayland_raw(_iouring)?$" AND NOT XSPE_GPU MATCHES "^(voodoo|sgx|pica|i915|amdgpu|nvrm|sw)$")
    message(FATAL_ERROR "XSPE_WINDOW_HOST=${XSPE_WINDOW_HOST_IS} with XSPE_GPU=${XSPE_GPU}: ${XSPE_WINDOW_HOST_IS} has no Vulkan surface "
        "(no libwayland-client) and shows no dma-buf yet, only a picture in memory: a raw GPU host "
        "(-DXSPE_GPU=amdgpu, i915, nvrm, sw), or another window host")
endif()
foreach(xspe_wh ${XSPE_WINDOW_HOST_NAMES})
    string(TOUPPER ${xspe_wh} xspe_wh_u)
    if(DEFINED CACHE{XSPE_WINDOW_${xspe_wh_u}})
        message(FATAL_ERROR "XSPE_WINDOW_${xspe_wh_u} follows XSPE_WINDOW_HOST: give -DXSPE_WINDOW_HOST=${xspe_wh}")
    endif()
    if(XSPE_WINDOW_HOST_IS STREQUAL xspe_wh)
        set(XSPE_WINDOW_${xspe_wh_u} ON)
    else()
        set(XSPE_WINDOW_${xspe_wh_u} OFF)
    endif()
endforeach()
# The window multiplexer (docs/window.md, "Several screens"): a machine with more than one screen
# (XSPE_MACHINE_SCREENS in its machine.cmake: the DS, the 3DS) shows each in a window of its own, a slot of the
# window state each (CTIL_WIN_N windows), a present target each. Off, or with one screen, the build has one window
# and nothing of the multiplexer: the screens stitched in it, as the machine lays them out. The none back end
# stitches them always (one framebuffer) unless its direct display has more than one.
if(NOT DEFINED XSPE_MACHINE_SCREENS)
    set(XSPE_MACHINE_SCREENS 1)
endif()
if(XSPE_MACHINE_SCREENS GREATER 1)
    set(xspe_mux_default ON)
else()
    set(xspe_mux_default OFF)
endif()
option(XSPE_WINDOW_MUX "a window a screen for a machine with several (the default: on for them, the DS and the 3DS)"
    ${xspe_mux_default})
if(XSPE_WINDOW_MUX AND XSPE_MACHINE_SCREENS GREATER 1 AND NOT XSPE_WINDOW_HOST_IS STREQUAL "none")
    set(XSPE_WINDOW_COUNT ${XSPE_MACHINE_SCREENS})
else()
    set(XSPE_WINDOW_COUNT 1)
endif()
xspe_switch(window-sdl3 VAR XSPE_WINDOW_SDL3 DOC "the window host is SDL 3 (XSPE_WINDOW_HOST=sdl3, or sdl)")
xspe_switch(window-x11-xcb VAR XSPE_WINDOW_X11_XCB DOC "the window host is X11 through XCB (XSPE_WINDOW_HOST=x11_xcb, or x11 where x11_raw cannot build)")
xspe_switch(window-x11-xlib VAR XSPE_WINDOW_X11_XLIB DOC "the window host is X11 through Xlib (XSPE_WINDOW_HOST=x11_xlib, or x11 without XCB)")
xspe_switch(window-x11-raw VAR XSPE_WINDOW_X11_RAW DOC "the window host is X11's wire protocol, spoken by us (XSPE_WINDOW_HOST=x11_raw, or x11)")
xspe_switch(window-x11-raw-iouring VAR XSPE_WINDOW_X11_RAW_IOURING DOC "the window host is X11's wire protocol on io_uring by raw Linux system calls (XSPE_WINDOW_HOST=x11_raw_iouring)")
xspe_switch(window-wayland-raw VAR XSPE_WINDOW_WAYLAND_RAW DOC "the window host is Wayland's wire protocol, spoken by us (XSPE_WINDOW_HOST=wayland_raw, or wayland)")
xspe_switch(window-wayland-raw-iouring VAR XSPE_WINDOW_WAYLAND_RAW_IOURING DOC "the window host is Wayland's wire protocol on io_uring by raw Linux system calls (XSPE_WINDOW_HOST=wayland_raw_iouring)")
xspe_switch(window-wayland-lease VAR XSPE_WINDOW_WAYLAND_LEASE DOC "the window host is a connector leased from the Wayland compositor, through atomic KMS (XSPE_WINDOW_HOST=wayland_lease)")
xspe_switch(window-win-raw VAR XSPE_WINDOW_WIN_RAW DOC "the window host is raw Win32 (XSPE_WINDOW_HOST=win_raw, or win)")
xspe_switch(window-win-gdi VAR XSPE_WINDOW_WIN_GDI DOC "the window host is Win32 drawn by the GDI alone (XSPE_WINDOW_HOST=win_gdi, or win on Windows 98)")
xspe_switch(window-android-sc VAR XSPE_WINDOW_ANDROID_SC DOC "the window host is the app's window with an ASurfaceControl (XSPE_WINDOW_HOST=android_sc, or android in an app from API 29)")
xspe_switch(window-android-ndk VAR XSPE_WINDOW_ANDROID_NDK DOC "the window host is the app's ANativeWindow (XSPE_WINDOW_HOST=android_ndk, or android in an app below API 29)")
xspe_switch(window-android-kms VAR XSPE_WINDOW_ANDROID_KMS DOC "the window host is the display through atomic KMS (XSPE_WINDOW_HOST=android_kms, or android rooted)")
xspe_switch(window-android-fbdev VAR XSPE_WINDOW_ANDROID_FBDEV DOC "the window host is the display's framebuffer (XSPE_WINDOW_HOST=android_fbdev, or android rooted below API 21)")
xspe_switch(window-none VAR XSPE_WINDOW_NONE DOC "the build has no window system (XSPE_WINDOW_HOST=none): offscreen, or the platform's direct display")
# The X server's facts (docs/window.md, "Build-time X11 facts"): with the window build model native, the target
# server is probed now (tools/x11probe: XSPE_X11_DISPLAY, else DISPLAY) and its facts baked into the kit
# (<build>/gen/x11facts.h: each extension's presence, opcode, events, errors and version, the root visual and depth,
# RandR's refresh, RENDER's format), so the back end asks nothing of them at start and leaves out an absent
# extension's code; dynamic, every fact is asked at run time (CI, or a build for another machine's server). The
# family's key is XSPE_WINDOW_MODEL (cmake/buildmodel.cmake, docs/build-models.md); the C sees
# KIT_MODEL_WINDOW_DYNAMIC 0 or 1 (cmake/window.cmake).
# wayland_raw's ways (src/hostisa/window/wayland_raw.lisp's :choices) are the solver's, from the facts of a
# compositor and of the kernel (cmake/wlprobe.cmake): native, the compositor XSPE_WAYLAND_DISPLAY (else
# WAYLAND_DISPLAY) is probed now and the kit has only the ways chosen; dynamic, every way is compiled and the run
# chooses at its connect (XSPE_WINDOW_FACTS :dynamic). wayland_lease has wayland_raw's ways, and its own `display'
# (src/hostisa/window/wayland_lease.lisp): a connector leased (the probe's :wl-drm-lease), else the toplevel.
if(XSPE_WINDOW_HOST_IS MATCHES "^wayland_(raw|raw_iouring|lease)$")
    set(XSPE_WAYLAND_DISPLAY "" CACHE STRING "the Wayland compositor to probe (XSPE_WINDOW_MODEL=native): a WAYLAND_DISPLAY; empty: WAYLAND_DISPLAY's")
    if(XSPE_WINDOW_MODEL STREQUAL "native")
        include(${CMAKE_CURRENT_LIST_DIR}/wlprobe.cmake)
        xspe_wl_probe()
    else()
        set(XSPE_WINDOW_FACTS ":dynamic")
    endif()
endif()
if(XSPE_WINDOW_HOST_IS MATCHES "^x11_")
    set(XSPE_X11_DISPLAY "" CACHE STRING "the X server to probe (XSPE_WINDOW_MODEL=native): a DISPLAY; empty: DISPLAY's")
    set(XSPE_X11_FACTS_BAKED OFF)
    set(XSPE_X11_HAS_XI2 ON)
    if(XSPE_WINDOW_MODEL STREQUAL "native")
        include(${CMAKE_CURRENT_LIST_DIR}/x11probe.cmake)
        xspe_x11_probe()
    endif()
endif()
# The input host (docs/hid.md, "Back ends"): the back end that writes the abstract HID state (src/lib/hid.lisp);
# only its file is compiled into the kit (cmake/kit.cmake), and the platform resolute's hid.c calls it with no
# indirection. Adding a back end is one row here and its file in kit.cmake. It follows the window host: the X11
# back ends read the window's own connection (x11_raw's one pump; XCB's for x11_xinput and x11_core, Xlib's through
# XGetXCBConnection), so each is available only with its window back end, and the default is the window's family.
if(NOT xspe_have_sdl3 OR CMAKE_C_COMPILER_ID STREQUAL "XCC" OR XSPE_KIT_CC STREQUAL "xcc")
    set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_sdl3 OFF)
    if(CMAKE_C_COMPILER_ID STREQUAL "XCC" OR XSPE_KIT_CC STREQUAL "xcc")
        set(XSPE_HOST_WHY_XSPE_INPUT_HOST_sdl3 "a system input library (not available with xcc; use evdev, x11_raw, or none)")
    endif()
endif()
set(xspe_x11raw_win OFF)
set(xspe_x11xcb_win OFF)
if(XSPE_WINDOW_HOST_IS STREQUAL "x11_raw" OR XSPE_WINDOW_HOST_IS STREQUAL "x11_raw_iouring")
    set(xspe_x11raw_win ON)
elseif(XSPE_WINDOW_HOST_IS STREQUAL "x11_xcb" OR XSPE_WINDOW_HOST_IS STREQUAL "x11_xlib")
    set(xspe_x11xcb_win ON)
endif()
foreach(xspe_ih x11_raw x11_raw_xi2 x11_raw_core)
    set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_${xspe_ih} ${xspe_x11raw_win})
endforeach()
if(xspe_x11raw_win AND XSPE_X11_FACTS_BAKED AND NOT XSPE_X11_HAS_XI2)
    set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_x11_raw_xi2 OFF)
    set(XSPE_HOST_WHY_XSPE_INPUT_HOST_x11_raw_xi2 "XI 2.0 on the probed X server (${XSPE_X11_PROBED})")
endif()
set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_x11_core ${xspe_x11xcb_win})
if(xspe_x11xcb_win AND TARGET PkgConfig::XSPE_PC_XCB_XINPUT)
    set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_x11_xinput ON)
else()
    set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_x11_xinput OFF)
endif()
if(XSPE_PLATFORM STREQUAL "unix" AND CMAKE_C_COMPILER_LOADED)
    include(CheckIncludeFile)
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
        check_include_file(linux/input.h XSPE_HAVE_EVDEV)
    elseif(CMAKE_SYSTEM_NAME STREQUAL "FreeBSD")
        check_include_file(dev/evdev/input.h XSPE_HAVE_EVDEV)
    endif()
    if(CMAKE_SYSTEM_NAME MATCHES "^(Linux|FreeBSD)$" AND NOT XSPE_HAVE_EVDEV)
        set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_evdev OFF)
        set(XSPE_HOST_WHY_XSPE_INPUT_HOST_evdev "evdev headers (<linux/input.h> or <dev/evdev/input.h>)")
    endif()
endif()
if(WIN32)
    find_library(XSPE_XINPUT_LIB NAMES xinput1_4 xinput9_1_0 xinput)
endif()
if(NOT WIN32 OR NOT XSPE_XINPUT_LIB)
    set(XSPE_HOST_AVAIL_XSPE_INPUT_HOST_rawinput_xinput OFF)
endif()
# auto (the default): pairs with the resolved window host; raw/lightweight first on native builds
# (e.g. x11_raw_xi2 on FreeBSD/Linux with x11_raw), broadest coverage on CI/non-native builds.
if(xspe_x11raw_win)
    if(xspe_win_native)
        set(xspe_input_auto =x11_raw_xi2,x11_raw_core,x11_raw,none)
    else()
        set(xspe_input_auto =x11_raw,x11_raw_xi2,x11_raw_core,none)
    endif()
elseif(xspe_x11xcb_win)
    set(xspe_input_auto =x11_xinput,x11_core,none)
elseif(XSPE_WINDOW_HOST_IS STREQUAL "win_raw")
    if(xspe_host_native)
        set(xspe_input_auto =sdl3,rawinput_xinput,rawinput_xinput_dll,rawinput,none)
    else()
        set(xspe_input_auto =sdl3,rawinput_xinput_dll,rawinput_xinput,rawinput,none)
    endif()
elseif(XSPE_WINDOW_HOST_IS STREQUAL "win_gdi")
    set(xspe_input_auto =winmm,none)
elseif(XSPE_WINDOW_HOST_IS MATCHES "^wayland_(raw|raw_iouring|lease)$")
    set(xspe_input_auto =evdev,none)
elseif(XSPE_WINDOW_HOST_IS STREQUAL "sdl3")
    set(xspe_input_auto =sdl3,none)
elseif(XSPE_PLATFORM STREQUAL "dos")
    set(xspe_input_auto =dos,none)
elseif(XSPE_PLATFORM STREQUAL "android")
    set(xspe_input_auto =ainput,evdev,none)
elseif(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_input_auto =lv2_pad,none)
else()
    set(xspe_input_auto =none)
endif()
xspe_host_option(XSPE_INPUT_HOST auto
    "the input host (the default: auto, pairing with XSPE_WINDOW_HOST; raw/lightweight first on native builds)"
    ROWS
    "auto|${xspe_input_auto}|the platform's best input back end that pairs with XSPE_WINDOW_HOST and builds"
    "sdl3|unix|SDL 3's gamepads, the window's keyboard (SDL's own key array, in place) and mouse (tools/ctil/resolute/sdl3/hidsdl.c)"
    "sdl|=sdl3|SDL: the newest SDL there is"
    "rawinput|unix:Windows|Win32's raw input (WM_INPUT): the keyboard, the keyboard as pad 0, and the mouse as the touch panels, with the win_raw window host (tools/ctil/resolute/win32/hidraw.c)"
    "rawinput_xinput|unix:Windows|Win32's raw input plus direct-linked XInput gamepads in slots 0..3 (tools/ctil/resolute/win32/hidraw.c, hidxinput.c)"
    "rawinput_xinput_dll|unix:Windows|Win32's raw input plus dynamically loaded XInput gamepads (xinput1_4/xinput1_3/xinput9_1_0) with Guide button support (tools/ctil/resolute/win32/hidraw.c, hidxinput.c)"
    "winmm|unix:Windows,win32|the Win32 window's keystroke and mouse button messages and winmm's joysticks (joyGetPosEx): Windows 95's calls, with the win_gdi or win_raw window host (tools/ctil/resolute/win32/hidmsg.c)"
    "dos|dos|the PC keyboard by the 8042 and the loader's IRQ 1 (set 1 to HID usages), the gameport at 201h (tools/ctil/resolute/dos/hiddos.c)"
    "x11_raw|unix|the x11_raw window's connection: XI2's raw events where the server has XI 2.0, else the core events, both compiled in (tools/ctil/resolute/hid/hidxraw.c)"
    "x11_raw_xi2|unix|the x11_raw window's connection, XI2's raw events alone: RawKeyPress/Release, RawButtonPress/Release, RawMotion (hid/hidxraw.c)"
    "x11_raw_core|unix|the x11_raw window's connection, the core events alone: KeyPress/Release, ButtonPress/Release, MotionNotify (hid/hidxraw.c)"
    "x11_xinput|unix|the x11_xcb or x11_xlib window's XCB connection, XI2's raw events through xcb-xinput (hid/hidxcb.c)"
    "x11_core|unix|the x11_xcb or x11_xlib window's XCB connection, the core events (hid/hidxcb.c)"
    "ainput|android+app|the app's AInputQueue, read without a wait on the pump, unbatched (View.requestUnbufferedDispatch) from API 30 (tools/ctil/resolute/android/ainput.c)"
    "evdev|android+root,unix:Linux,unix:FreeBSD|the kernel's input devices, /dev/input/event*, read raw without a wait (tools/ctil/resolute/unix/evdev.c)"
    "android|=ainput,evdev|Android's input: the app's queue, or evdev when rooted"
    "x11|=x11_raw,x11_xinput,x11_core|the X11 window's own connection: x11_raw with the raw window, else XI2 through XCB, else XCB's core events"
    "lv2_pad|lv2|the PS3's pads through the firmware's cellPad (tools/ctil/resolute/lv2/padlv2.c)"
    "none|unix,dos,android,win32,lv2|no device: slot 0 a pad with nothing pressed, the pad script still driving the state")
foreach(xspe_ih ${XSPE_INPUT_HOST_NAMES})
    string(TOUPPER ${xspe_ih} xspe_ih_u)
    if(DEFINED CACHE{XSPE_INPUT_${xspe_ih_u}})
        message(FATAL_ERROR "XSPE_INPUT_${xspe_ih_u} follows XSPE_INPUT_HOST: give -DXSPE_INPUT_HOST=${xspe_ih}")
    endif()
    if(XSPE_INPUT_HOST_IS STREQUAL xspe_ih)
        set(XSPE_INPUT_${xspe_ih_u} ON)
    else()
        set(XSPE_INPUT_${xspe_ih_u} OFF)
    endif()
endforeach()
# the raw input's messages come to win_raw's window procedure (docs/hid.md, "The rawinput back end")
if(XSPE_INPUT_HOST_IS MATCHES "^rawinput" AND NOT XSPE_WINDOW_HOST_IS STREQUAL "win_raw")
    message(FATAL_ERROR "XSPE_INPUT_HOST=${XSPE_INPUT_HOST} takes its messages from the win_raw window host, not "
        "${XSPE_WINDOW_HOST_IS}: -DXSPE_WINDOW_HOST=win, or another input host")
endif()
# winmm's messages come to winwin.c's window procedure (docs/hid.md, "The winmm back end")
if(XSPE_INPUT_HOST_IS STREQUAL "winmm" AND NOT XSPE_WINDOW_HOST_IS MATCHES "^win_(gdi|raw)$")
    message(FATAL_ERROR "XSPE_INPUT_HOST=winmm takes its messages from the win_gdi or win_raw window host, not "
        "${XSPE_WINDOW_HOST_IS}: -DXSPE_WINDOW_HOST=win, or another input host")
endif()
if(XSPE_WINDOW_HOST_IS MATCHES "^wayland_(raw|raw_iouring|lease)$" AND NOT XSPE_INPUT_HOST_IS MATCHES "^(none|evdev)$")
    message(FATAL_ERROR "XSPE_INPUT_HOST=${XSPE_INPUT_HOST} with XSPE_WINDOW_HOST=${XSPE_WINDOW_HOST_IS}: it binds no "
        "wl_seat, and ${XSPE_INPUT_HOST_IS} reads another window's events: -DXSPE_INPUT_HOST=none or evdev")
endif()
xspe_switch(input-sdl3 VAR XSPE_INPUT_SDL3 DOC "the input host is SDL 3 (XSPE_INPUT_HOST=sdl3)")
xspe_switch(input-dos VAR XSPE_INPUT_DOS DOC "the input host is the PC's keyboard and gameport (XSPE_INPUT_HOST=dos)")
xspe_switch(input-rawinput VAR XSPE_INPUT_RAWINPUT DOC "the input host is Win32's raw input (XSPE_INPUT_HOST=rawinput)")
xspe_switch(input-rawinput-xinput VAR XSPE_INPUT_RAWINPUT_XINPUT DOC "the input host is Win32's raw input with direct-linked XInput (XSPE_INPUT_HOST=rawinput_xinput)")
xspe_switch(input-rawinput-xinput-dll VAR XSPE_INPUT_RAWINPUT_XINPUT_DLL DOC "the input host is Win32's raw input with dynamically loaded XInput (XSPE_INPUT_HOST=rawinput_xinput_dll)")
xspe_switch(input-winmm VAR XSPE_INPUT_WINMM DOC "the input host is the Win32 window's messages and winmm's joysticks (XSPE_INPUT_HOST=winmm)")
xspe_switch(input-ainput VAR XSPE_INPUT_AINPUT DOC "the input host is the Android app's AInputQueue (XSPE_INPUT_HOST=ainput, or android in an app)")
xspe_switch(input-evdev VAR XSPE_INPUT_EVDEV DOC "the input host is evdev, /dev/input/event* (XSPE_INPUT_HOST=evdev, or android rooted)")
# one connection, one pump: the raw input reads the raw window's socket, XCB's input the XCB connection
if(XSPE_INPUT_HOST_IS MATCHES "^x11_raw" AND NOT XSPE_WINDOW_HOST_IS MATCHES "^x11_raw(_iouring)?$")
    message(FATAL_ERROR "XSPE_INPUT_HOST=${XSPE_INPUT_HOST} reads the x11_raw window's connection, and the window host is "
        "${XSPE_WINDOW_HOST_IS}: -DXSPE_WINDOW_HOST=x11_raw (or x11_raw_iouring), or -DXSPE_INPUT_HOST=x11 (the window's own)")
endif()
if(XSPE_INPUT_HOST_IS MATCHES "^x11_(xinput|core)$" AND NOT XSPE_WINDOW_HOST_IS MATCHES "^x11_(xcb|xlib)$")
    message(FATAL_ERROR "XSPE_INPUT_HOST=${XSPE_INPUT_HOST} reads an XCB connection, x11_xcb's or x11_xlib's (through "
        "XGetXCBConnection), and the window host is ${XSPE_WINDOW_HOST_IS}: -DXSPE_WINDOW_HOST=x11_xcb, or "
        "-DXSPE_INPUT_HOST=x11 (the window's own)")
endif()
if(XSPE_INPUT_HOST_IS STREQUAL "x11_raw_xi2" AND XSPE_X11_FACTS_BAKED AND NOT XSPE_X11_HAS_XI2)
    message(FATAL_ERROR "XSPE_INPUT_HOST=x11_raw_xi2: the X server probed (${XSPE_X11_PROBED}) has no XI 2.0: "
        "-DXSPE_INPUT_HOST=x11_raw_core, or x11_raw")
endif()
xspe_switch(input-x11-raw VAR XSPE_INPUT_X11_RAW DOC "the input host is the x11_raw window's connection, XI2 or the core events (XSPE_INPUT_HOST=x11_raw)")
xspe_switch(input-x11-raw-xi2 VAR XSPE_INPUT_X11_RAW_XI2 DOC "the input host is the x11_raw window's XI2 raw events (XSPE_INPUT_HOST=x11_raw_xi2)")
xspe_switch(input-x11-raw-core VAR XSPE_INPUT_X11_RAW_CORE DOC "the input host is the x11_raw window's core events (XSPE_INPUT_HOST=x11_raw_core)")
xspe_switch(input-x11-xinput VAR XSPE_INPUT_X11_XINPUT DOC "the input host is XI2 through xcb-xinput (XSPE_INPUT_HOST=x11_xinput)")
xspe_switch(input-x11-core VAR XSPE_INPUT_X11_CORE DOC "the input host is XCB's core events (XSPE_INPUT_HOST=x11_core)")
xspe_switch(input-none VAR XSPE_INPUT_NONE DOC "the build has no input device (XSPE_INPUT_HOST=none): the pad script alone")
if(XSPE_WINDOW_COUNT GREATER 1)
    set(XSPE_WINDOW_MUXED ON)
else()
    set(XSPE_WINDOW_MUXED OFF)
endif()
xspe_switch(window-mux VAR XSPE_WINDOW_MUXED DOC "a window a screen (XSPE_WINDOW_MUX with a machine of several screens and a window system)")

# The wait host (docs/hostisa.md, "The deadline wait"): how the run loop's one deadline wait a frame waits, the
# back ends' fds with it (the X connection, the audio device's poll descriptors, a DRM fd, evdev), one a build and
# never a run-time switch; each row a command table src/hostisa/wait/<host>.lisp the frame's solver prices.
# Implemented here: kevent, io_uring, epoll, poll, select (tools/ctil/resolute/unix/framewait.h); the others are
# declared rows (their tables), refused until written. Windows keeps its waits (win32.c), DOS its polling (dos.c).
if(XSPE_PLATFORM STREQUAL "dos" OR XSPE_PLATFORM STREQUAL "lv2" OR XSPE_ON_WINDOWS)
    set(xspe_wait_auto =native)
elseif(XSPE_PLATFORM STREQUAL "android")
    # io_uring left out: Android's app seccomp filter refuses it (Android 13 and later), and a run it refuses loses
    # the frame table (framewait.h); XSPE_WAIT_HOST=io_uring still builds it, for a run outside an app's filter
    set(xspe_wait_auto =epoll,poll,select)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    if(xspe_host_native)
        set(xspe_wait_auto =io_uring,epoll,poll,select)
    else()
        # CI / non-native Linux: poll covers every Linux kernel and glibc (epoll_pwait2 needs Linux 5.11 / glibc 2.35)
        set(xspe_wait_auto =poll,select)
    endif()
elseif(CMAKE_SYSTEM_NAME MATCHES "^(FreeBSD|DragonFly|NetBSD|OpenBSD|Darwin)$")
    set(xspe_wait_auto =kevent,poll,select)
elseif(CMAKE_SYSTEM_NAME MATCHES "^(SunOS)$")
    set(xspe_wait_auto =port,devpoll,poll,select)
elseif(CMAKE_SYSTEM_NAME STREQUAL "AIX")
    set(xspe_wait_auto =pollset,poll,select)
else()
    set(xspe_wait_auto =poll,select)
endif()
# epoll_pwait2 check on Linux (Linux 5.11+, glibc 2.35+): older hosts fall back cleanly to poll under auto;
# xcc's libc provides poll and select (not epoll_pwait2), so auto resolves to poll under CMAKE_C_COMPILER=xcc
if(CMAKE_C_COMPILER_ID STREQUAL "XCC")
    set(XSPE_HOST_AVAIL_XSPE_WAIT_HOST_epoll OFF)
    set(XSPE_HOST_WHY_XSPE_WAIT_HOST_epoll "epoll_pwait2 in xcc's libc (use poll or select)")
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND XSPE_PLATFORM STREQUAL "unix" AND CMAKE_C_COMPILER_LOADED)
    include(CheckSymbolExists)
    set(xspe_saved_req_defs "${CMAKE_REQUIRED_DEFINITIONS}")
    list(APPEND CMAKE_REQUIRED_DEFINITIONS -D_GNU_SOURCE)
    check_symbol_exists(epoll_pwait2 "sys/epoll.h" XSPE_HAVE_EPOLL_PWAIT2)
    set(CMAKE_REQUIRED_DEFINITIONS "${xspe_saved_req_defs}")
    if(NOT XSPE_HAVE_EPOLL_PWAIT2)
        set(XSPE_HOST_AVAIL_XSPE_WAIT_HOST_epoll OFF)
        set(XSPE_HOST_WHY_XSPE_WAIT_HOST_epoll "epoll_pwait2 in <sys/epoll.h> (Linux 5.11 / glibc 2.35)")
    endif()
endif()
# io_uring (framewait.h by uring.h's system calls), on Linux's unix platform and on Android: <linux/io_uring.h> with
# the absolute TIMEOUT (Linux 5.5's headers); on the unix platform's native model also a kernel that allows it
# (kernel.io_uring_disabled, read above for the network host) and has the absolute TIMEOUT (5.5). Another model, and
# Android, build it, and a run says when the kernel refuses it (a seccomp filter, SELinux, an older kernel): the
# frame table off, pace-wait's order
set(xspe_wait_uring_why "")
if(CMAKE_C_COMPILER_LOADED AND ((XSPE_PLATFORM STREQUAL "unix" AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
        OR XSPE_PLATFORM STREQUAL "android"))
    include(CheckSymbolExists)
    check_symbol_exists(IORING_TIMEOUT_ABS "linux/io_uring.h" XSPE_HAVE_IORING_TIMEOUT_ABS)
    if(NOT XSPE_HAVE_IORING_TIMEOUT_ABS)
        set(xspe_wait_uring_why "IORING_TIMEOUT_ABS in <linux/io_uring.h> (Linux 5.5's headers)")
    endif()
endif()
if(xspe_wait_uring_why STREQUAL "" AND XSPE_PLATFORM STREQUAL "unix" AND NOT xspe_net_uring_kernel)
    set(xspe_wait_uring_why "a kernel that allows io_uring (kernel.io_uring_disabled is ${xspe_uring_off})")
endif()
if(xspe_wait_uring_why STREQUAL "" AND xspe_host_native AND XSPE_PLATFORM STREQUAL "unix"
        AND CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
    string(REGEX MATCH "^[0-9]+\\.[0-9]+" xspe_kernel_version "${CMAKE_HOST_SYSTEM_VERSION}")
    if(xspe_kernel_version AND xspe_kernel_version VERSION_LESS 5.5)
        set(xspe_wait_uring_why "Linux 5.5 (an absolute IORING_OP_TIMEOUT); this kernel is ${CMAKE_HOST_SYSTEM_VERSION}")
    endif()
endif()
if(NOT xspe_wait_uring_why STREQUAL "")
    set(XSPE_HOST_AVAIL_XSPE_WAIT_HOST_io_uring OFF)
    set(XSPE_HOST_WHY_XSPE_WAIT_HOST_io_uring "${xspe_wait_uring_why}")
endif()
# the declared rows, refused until written
foreach(h port devpoll pollset)
    set(XSPE_HOST_AVAIL_XSPE_WAIT_HOST_${h} OFF)
endforeach()
xspe_host_option(XSPE_WAIT_HOST auto
    "the run loop's deadline wait (the default: auto, the platform's best)"
    ROWS
    "kevent|unix:FreeBSD,unix:DragonFly,unix:NetBSD,unix:OpenBSD,unix:Darwin|kqueue's kevent: the fds' EVFILT_READ changes and the wait in one call, the deadline its timeout"
    "epoll|unix:Linux,android>=35|epoll_pwait2 with a timespec deadline (bionic has it from API 35)"
    "io_uring|unix:Linux,android|io_uring: the fds' POLL_ADD and an absolute TIMEOUT for the deadline in one io_uring_enter, completions from the CQ ring (Android's auto leaves it out: its app seccomp filter refuses it)"
    "poll|unix,android|poll(2) with a millisecond timeout, the last millisecond slept by clock_nanosleep: the portable floor"
    "select|unix,android|select(2) with a timeval: the oldest floor"
    "port|unix:SunOS|Solaris and illumos event ports: port_associate, port_getn with a timespec (declared)"
    "devpoll|unix:SunOS|Solaris's /dev/poll: DP_POLL with a millisecond timeout (declared)"
    "pollset|unix:AIX|AIX's pollset_poll (declared)"
    "native|dos,unix:Windows,win32,lv2|the platform's own: DOS polls the clock and the retrace, Windows its waitable timer and WaitForMultipleObjectsEx, the PS3 sys_timer_usleep"
    "nt_raw|unix:Windows,win32>=500|raw ntdll.dll NtWaitForMultipleObjects with waitable timer (Windows NT)"
    "auto|${xspe_wait_auto}|the platform's best that builds")
if(XSPE_PLATFORM STREQUAL "android" AND XSPE_WAIT_HOST STREQUAL "auto")
    message(STATUS "XSPE_WAIT_HOST=auto leaves io_uring out on Android: Android's app seccomp filter refuses it "
        "(XSPE_WAIT_HOST=io_uring builds it, and its run says a refusal)")
endif()

# The kernel multi-object syncpoint host (docs/hostisa.md, "Syncpoint hosts (XSPE_SYNC_HOST)"):
# chosen at build time alongside futex/condvar, which always keeps single-object waits; the cost
# model (core:concplan) decides where multi-object waits use it.
set(xspe_sync_ntsync_why "")
if(NOT XSPE_THREADS_HOST)
    set(xspe_sync_ntsync_why "host threads (XSPE_THREADS_HOST=ON)")
elseif(CMAKE_C_COMPILER_LOADED AND XSPE_PLATFORM STREQUAL "unix" AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
    include(CheckIncludeFile)
    check_include_file("linux/ntsync.h" XSPE_HAVE_LINUX_NTSYNC_H)
    if(NOT XSPE_HAVE_LINUX_NTSYNC_H)
        set(xspe_sync_ntsync_why "<linux/ntsync.h> (Linux 6.14's headers)")
    endif()
elseif(CMAKE_C_COMPILER_LOADED AND XSPE_PLATFORM STREQUAL "unix" AND CMAKE_SYSTEM_NAME STREQUAL "FreeBSD")
    include(CheckIncludeFile)
    check_include_file("dev/ntsync/ntsync.h" XSPE_HAVE_FREEBSD_NTSYNC_H)
    if(NOT XSPE_HAVE_FREEBSD_NTSYNC_H)
        set(xspe_sync_ntsync_why "<dev/ntsync/ntsync.h> (FreeBSD ntsync.ko headers)")
    endif()
else()
    set(xspe_sync_ntsync_why "Linux or FreeBSD host threads")
endif()
if(NOT xspe_sync_ntsync_why STREQUAL "")
    set(XSPE_HOST_AVAIL_XSPE_SYNC_HOST_ntsync OFF)
    set(XSPE_HOST_WHY_XSPE_SYNC_HOST_ntsync "${xspe_sync_ntsync_why}")
endif()
set(xspe_sync_nt_raw_why "")
if(NOT XSPE_THREADS_HOST)
    set(xspe_sync_nt_raw_why "host threads (XSPE_THREADS_HOST=ON)")
elseif(NOT XSPE_ON_WINDOWS)
    set(xspe_sync_nt_raw_why "Windows NT host threads")
elseif(DEFINED XSPE_WIN32_LEVEL AND XSPE_WIN32_LEVEL LESS 500)
    set(xspe_sync_nt_raw_why "Windows NT ntdll.dll (not Windows 9x)")
endif()
if(NOT xspe_sync_nt_raw_why STREQUAL "")
    set(XSPE_HOST_AVAIL_XSPE_SYNC_HOST_nt_raw OFF)
    set(XSPE_HOST_WHY_XSPE_SYNC_HOST_nt_raw "${xspe_sync_nt_raw_why}")
endif()
if(XSPE_THREADS_HOST AND xspe_host_native AND XSPE_PLATFORM STREQUAL "unix"
        AND CMAKE_SYSTEM_NAME MATCHES "^(Linux|FreeBSD)$" AND EXISTS "/dev/ntsync"
        AND xspe_sync_ntsync_why STREQUAL "")
    set(xspe_sync_auto =ntsync,futex)
else()
    set(xspe_sync_auto =futex)
endif()
xspe_host_option(XSPE_SYNC_HOST auto
    "the kernel multi-object syncpoint wait alongside futex (the default: auto, the platform's best)"
    ROWS
    "ntsync|unix:Linux,unix:FreeBSD|/dev/ntsync atomic multi-object wait-any and wait-all alongside futex"
    "nt_raw|unix:Windows,win32>=500|raw ntdll.dll sync (NtAlertThreadByThreadId, NtWaitForAlertByThreadId, NtWaitForMultipleObjects)"
    "futex|unix,android,win32,dos,lv2|futex and condvar alone (no kernel multi-object syncpoint)"
    "auto|${xspe_sync_auto}|the platform's best that builds")
if(XSPE_SYNC_HOST_IS MATCHES "^(ntsync|nt_raw)$" AND XSPE_THREADS_HOST)
    set(XSPE_SYNC_NTSYNC ON)
else()
    set(XSPE_SYNC_NTSYNC OFF)
endif()
xspe_switch(sync-ntsync VAR XSPE_SYNC_NTSYNC
    DOC "kernel multi-object syncpoint wait (/dev/ntsync or Windows nt_raw) alongside futex (XSPE_SYNC_HOST=ntsync|nt_raw)")
if(XSPE_SYNC_HOST_IS STREQUAL "nt_raw" AND XSPE_THREADS_HOST)
    set(XSPE_SYNC_NT_RAW ON)
else()
    set(XSPE_SYNC_NT_RAW OFF)
endif()
xspe_switch(sync-nt-raw VAR XSPE_SYNC_NT_RAW
    DOC "raw Windows ntdll.dll sync (NtAlertThreadByThreadId, NtWaitForAlertByThreadId, NtWaitForMultipleObjects; XSPE_SYNC_HOST=nt_raw)")

# ---- <build>/gen/build.lisp ----

# the host map: how a guest address becomes an offset in the flat 4 GiB (src/core/mem.lisp, HOST-EA):
# flat (the low 32 bits), r4o28 (the {4:28} map of a 64-bit guest), or xor:<hex> (guest XOR k). A
# 32-bit CPU host (XSPE_HOST=i386) defaults to r4o28, every other to flat.
# A machine may give an i386 host's defaults in its machine.cmake: XSPE_MACHINE_I386_MAP, XSPE_MACHINE_I386_MEM and
# XSPE_MACHINE_I386_REGIONS (the PS3: flat, regions, its regions' mask).
if(XSPE_HOST STREQUAL "i386" AND XSPE_MACHINE_I386_MAP)
    set(xspe_host_map_default ${XSPE_MACHINE_I386_MAP})
elseif(XSPE_HOST STREQUAL "i386")
    set(xspe_host_map_default r4o28)
else()
    set(xspe_host_map_default flat)
endif()
set(XSPE_HOST_MAP ${xspe_host_map_default} CACHE STRING "the host map: flat, r4o28 or xor:<hex> (src/core/mem.lisp)")
# a 32-bit host's guest memory (cmake/i386host.cmake): the build model's :mem-size is the bytes of
# offsets there are, which the descriptions' own areas must fit in (src/lib/util.lisp's staging area)
set(xspe_host_mem_default window)
set(xspe_host_mem_regions_default 0x7FFE)
if(XSPE_HOST STREQUAL "i386" AND XSPE_MACHINE_I386_MEM)
    set(xspe_host_mem_default ${XSPE_MACHINE_I386_MEM})
endif()
if(XSPE_HOST STREQUAL "i386" AND XSPE_MACHINE_I386_REGIONS)
    set(xspe_host_mem_regions_default ${XSPE_MACHINE_I386_REGIONS})
endif()
# on 32-bit Windows a machine may give its own regions and their places (XSPE_MACHINE_I386_WIN32_REGIONS,
# XSPE_MACHINE_I386_WIN32_PLACE): a process there has only 00400000h-7FFFFFFFh as its own, and the shared
# arena 80000000h-BFFFFFFFh on Windows 9x (docs/design.md, "The PS3 on a 32-bit host")
set(xspe_host_mem_place_default "")
if(XSPE_HOST STREQUAL "i386" AND XSPE_PLATFORM STREQUAL "win32" AND XSPE_MACHINE_I386_WIN32_REGIONS)
    set(xspe_host_mem_regions_default ${XSPE_MACHINE_I386_WIN32_REGIONS})
    set(xspe_host_mem_place_default "${XSPE_MACHINE_I386_WIN32_PLACE}")
endif()
set(XSPE_HOST_MEM ${xspe_host_mem_default} CACHE STRING "an i386 host's guest memory: window or regions (cmake/i386host.cmake); a PS3 host's is a window")
set_property(CACHE XSPE_HOST_MEM PROPERTY STRINGS window regions)
# 1 GiB, or on LV2 what the machine asks for: the PS3 as a host has little room for addresses (docs/ps3-host.md)
set(xspe_host_mem_window_default 1073741824)
if(XSPE_PLATFORM STREQUAL "lv2" AND XSPE_MACHINE_MEM_WINDOW)
    set(xspe_host_mem_window_default ${XSPE_MACHINE_MEM_WINDOW})
endif()
set(XSPE_HOST_MEM_WINDOW ${xspe_host_mem_window_default} CACHE STRING "XSPE_HOST_MEM=window: its bytes (a power of two)")
set(XSPE_HOST_MEM_REGIONS ${xspe_host_mem_regions_default} CACHE STRING "XSPE_HOST_MEM=regions: the mask of 256 MiB regions")
if(NOT XSPE_HOST_MEM MATCHES "^(window|regions)$")
    message(FATAL_ERROR "XSPE_HOST_MEM=${XSPE_HOST_MEM}: window or regions")
endif()
# XSPE_HOST_MEM_PLACE: where the regions layout puts the regions that are not at their own address, a list of
# G:H (guest region G, hex, at host region H, all 256 MiB of it) or G:H/BITS (at host region H's first
# 2^BITS bytes, the offsets past them aliasing into those); the win32 resolute's (tools/ctil/resolute/unix/unix.h,
# CTIL_MEM_PLACE). The map stays the description's flat one: the offsets are the guest's addresses, and only
# the resolute's step from an offset to a host address differs, so the interpreters, the HLE and the host calls
# see one memory. The recompilers address guest memory as host-mem-base plus the offset, so they are refused
set(XSPE_HOST_MEM_PLACE "${xspe_host_mem_place_default}" CACHE STRING
    "XSPE_HOST_MEM=regions on win32: the regions not at their own address, G:H or G:H/BITS (hex regions)")
set(xspe_mem_place_c "")
if(XSPE_HOST_MEM_PLACE)
    if(NOT XSPE_HOST STREQUAL "i386" OR NOT XSPE_HOST_MEM STREQUAL "regions" OR NOT XSPE_PLATFORM STREQUAL "win32")
        message(FATAL_ERROR "XSPE_HOST_MEM_PLACE=${XSPE_HOST_MEM_PLACE}: the places of the regions layout on win32 "
            "(XSPE_HOST=i386, XSPE_HOST_MEM=regions, XSPE_PLATFORM=win32); this build is ${XSPE_HOST}, "
            "${XSPE_HOST_MEM}, ${XSPE_PLATFORM}")
    endif()
    if(NOT XSPE_MACHINE_INTERP)
        message(FATAL_ERROR "XSPE_HOST_MEM_PLACE=${XSPE_HOST_MEM_PLACE}: the recompilers address guest memory as "
            "host-mem-base plus the offset, which placed regions are not; the guests run in their interpreters: "
            "-DXSPE_MACHINE_INTERP=ON")
    endif()
    math(EXPR xspe_regions_mask "${XSPE_HOST_MEM_REGIONS} & 0xFFFF")
    set(xspe_place_used 0)
    foreach(r RANGE 15)
        set(xspe_place_host_${r} ${r})
        set(xspe_place_bits_${r} 28)
    endforeach()
    foreach(p ${XSPE_HOST_MEM_PLACE})
        if(NOT p MATCHES "^([0-9A-Fa-f]):([0-9A-Fa-f])(/([0-9]+))?$")
            message(FATAL_ERROR "XSPE_HOST_MEM_PLACE: ${p} is not G:H or G:H/BITS (hex regions)")
        endif()
        math(EXPR g "0x${CMAKE_MATCH_1}")
        math(EXPR h "0x${CMAKE_MATCH_2}")
        set(bits 28)
        if(CMAKE_MATCH_4)
            set(bits ${CMAKE_MATCH_4})
        endif()
        if(bits LESS 16 OR bits GREATER 28)
            message(FATAL_ERROR "XSPE_HOST_MEM_PLACE: ${p}: BITS from 16 (the host's 64 KiB granule) to 28")
        endif()
        if(h EQUAL 0)
            message(FATAL_ERROR "XSPE_HOST_MEM_PLACE: ${p}: no place is at host region 0 (its null page is where a "
                "region that is not memory goes)")
        endif()
        math(EXPR is_mem "(${xspe_regions_mask} >> ${g}) & 1")
        if(NOT is_mem)
            message(FATAL_ERROR "XSPE_HOST_MEM_PLACE: ${p}: region ${CMAKE_MATCH_1} is not memory "
                "(XSPE_HOST_MEM_REGIONS=${XSPE_HOST_MEM_REGIONS})")
        endif()
        set(xspe_place_host_${g} ${h})
        set(xspe_place_bits_${g} ${bits})
    endforeach()
    # each host region holds one place
    set(xspe_place_list "")
    foreach(r RANGE 15)
        math(EXPR is_mem "(${xspe_regions_mask} >> ${r}) & 1")
        if(is_mem)
            math(EXPR bit "1 << ${xspe_place_host_${r}}")
            math(EXPR twice "${xspe_place_used} & ${bit}")
            if(twice)
                message(FATAL_ERROR "XSPE_HOST_MEM_PLACE=${XSPE_HOST_MEM_PLACE}: two regions at host region "
                    "${xspe_place_host_${r}} (XSPE_HOST_MEM_REGIONS=${XSPE_HOST_MEM_REGIONS})")
            endif()
            math(EXPR xspe_place_used "${xspe_place_used} | ${bit}")
            math(EXPR base "${xspe_place_host_${r}} << 28" OUTPUT_FORMAT HEXADECIMAL)
            math(EXPR mask "(1 << ${xspe_place_bits_${r}}) - 1" OUTPUT_FORMAT HEXADECIMAL)
            list(APPEND xspe_place_list "{${base}u,${mask}u}")
        else()
            list(APPEND xspe_place_list "{0u,0u}")
        endif()
    endforeach()
    list(JOIN xspe_place_list "," xspe_mem_place_c)
    # in a header of the build, not a -D: a compiler launcher's shell would take its braces for brace expansion
    file(CONFIGURE OUTPUT ${CMAKE_BINARY_DIR}/gen/memplace.h CONTENT
        "/* XSPE_HOST_MEM_PLACE=${XSPE_HOST_MEM_PLACE} (cmake/switch.cmake): each region's host base and mask */\n#define CTIL_MEM_PLACE ${xspe_mem_place_c}\n")
    message(STATUS "XSPE_HOST_MEM_PLACE=${XSPE_HOST_MEM_PLACE}: regions ${XSPE_HOST_MEM_REGIONS} placed")
endif()
# :mem-regions, the mask of the 256 MiB regions of offsets that are memory (the window's, the regions', all 16)
# the PS3 as the host has a window too, 1 GiB by default: a 64-bit CPU, but 256 MiB of RAM (cmake/lv2plat.cmake)
if(XSPE_PLATFORM STREQUAL "lv2" AND NOT XSPE_HOST_MEM STREQUAL "window")
    message(FATAL_ERROR "XSPE_PLATFORM=lv2: guest memory is a window (XSPE_HOST_MEM=window), not ${XSPE_HOST_MEM}")
endif()
if((XSPE_HOST STREQUAL "i386" OR XSPE_PLATFORM STREQUAL "lv2") AND XSPE_HOST_MEM STREQUAL "window")
    set(xspe_mem_size ${XSPE_HOST_MEM_WINDOW})
    math(EXPR xspe_mem_regions "(1 << ((${XSPE_HOST_MEM_WINDOW} + 268435455) / 268435456)) - 1" OUTPUT_FORMAT HEXADECIMAL)
elseif(XSPE_HOST STREQUAL "i386")
    set(xspe_mem_size 4294967296)
    math(EXPR xspe_mem_regions "${XSPE_HOST_MEM_REGIONS} & 0xFFFF" OUTPUT_FORMAT HEXADECIMAL)
else()
    set(xspe_mem_size 4294967296)
    set(xspe_mem_regions 0xFFFF)
endif()
string(REPLACE "0x" "#x" xspe_mem_regions_lisp ${xspe_mem_regions})
# :code-size, the bytes of the recompiler's code region where the host has to share out its memory (src/rec/hosts.lisp)
set(xspe_code_size_lisp)
if(XSPE_PLATFORM STREQUAL "lv2")
    include(${CMAKE_CURRENT_LIST_DIR}/lv2mem.cmake)
    math(EXPR xspe_code_size_lisp "${xspe_lv2_code_mib} * 1048576")
    set(xspe_code_size_lisp " :code-size ${xspe_code_size_lisp}")
endif()
# :net-sockets, the number of sockets of the network state (src/lib/net.lisp): the machine's, from its
# machine.cmake (XSPE_MACHINE_NET_SOCKETS), else 32
if(NOT XSPE_MACHINE_NET_SOCKETS)
    set(XSPE_MACHINE_NET_SOCKETS 32)
endif()
if(NOT XSPE_MACHINE_NET_SOCKETS MATCHES "^[1-9][0-9]*$")
    message(FATAL_ERROR "XSPE_MACHINE_NET_SOCKETS=${XSPE_MACHINE_NET_SOCKETS}: a count of sockets")
endif()
# :rt-targets, the render-target cache capacity (src/core/gfx/state.lisp, src/core/gfx/rtcache.lisp):
# the machine's, from its machine.cmake (XSPE_MACHINE_RT_TARGETS), else 128
if(NOT XSPE_MACHINE_RT_TARGETS)
    set(XSPE_MACHINE_RT_TARGETS 128)
endif()
if(NOT XSPE_MACHINE_RT_TARGETS MATCHES "^[1-9][0-9]*$")
    message(FATAL_ERROR "XSPE_MACHINE_RT_TARGETS=${XSPE_MACHINE_RT_TARGETS}: a count of render targets")
endif()
math(EXPR xspe_rt_targets_pow2 "${XSPE_MACHINE_RT_TARGETS} & (${XSPE_MACHINE_RT_TARGETS} - 1)")
if(NOT xspe_rt_targets_pow2 EQUAL 0)
    message(FATAL_ERROR "XSPE_MACHINE_RT_TARGETS=${XSPE_MACHINE_RT_TARGETS}: must be a power of 2")
endif()
# :display-fourcc, the machine's display buffers' DRM format (XSPE_MACHINE_DISPLAY_FOURCC, 4 characters, from its
# machine.cmake) as the number DRM gives it, the first character the low byte; 0 for a machine that names none
set(xspe_display_fourcc 0)
if(XSPE_MACHINE_DISPLAY_FOURCC)
    if(NOT XSPE_MACHINE_DISPLAY_FOURCC MATCHES "^[A-Za-z0-9 ][A-Za-z0-9 ][A-Za-z0-9 ][A-Za-z0-9 ]$")
        message(FATAL_ERROR "XSPE_MACHINE_DISPLAY_FOURCC=${XSPE_MACHINE_DISPLAY_FOURCC}: a DRM fourcc of 4 characters")
    endif()
    file(WRITE ${CMAKE_BINARY_DIR}/gen/fourcc.txt "${XSPE_MACHINE_DISPLAY_FOURCC}")
    file(READ ${CMAKE_BINARY_DIR}/gen/fourcc.txt xspe_fc_hex HEX)
    string(SUBSTRING ${xspe_fc_hex} 0 2 b0)
    string(SUBSTRING ${xspe_fc_hex} 2 2 b1)
    string(SUBSTRING ${xspe_fc_hex} 4 2 b2)
    string(SUBSTRING ${xspe_fc_hex} 6 2 b3)
    set(xspe_display_fourcc "#x${b3}${b2}${b1}${b0}")
endif()
# :abi, the calling convention the machine's programs are compiled to (XSPE_MACHINE_ABI in its machine.cmake: a
# name of src/core/abi.lisp's DEFABI), none (no facts) for a machine that names none; :stack-ram, the RAM a well-behaved stack
# lives in, mapped directly (XSPE_MACHINE_STACK_RAM: BASE+SIZE ranges in hex, each SIZE a power of two and BASE a
# multiple of it; docs/relaxations.md, "The guest stack is always ours"), nil for none: the recompiler then never
# addresses the stack directly
if(XSPE_MACHINE_ABI)
    if(NOT XSPE_MACHINE_ABI MATCHES "^[a-z0-9-]+$")
        message(FATAL_ERROR "XSPE_MACHINE_ABI=${XSPE_MACHINE_ABI}: the name of an ABI of src/core/abi.lisp")
    endif()
    set(xspe_abi_lisp ":${XSPE_MACHINE_ABI}")
else()
    set(xspe_abi_lisp ":none")
endif()
# the direct stack (docs/relaxations.md, "The guest stack is always ours"): on in hle, which takes the programs'
# conventions as given, off in mle and lle, which run the console's own system code on its terms; -DXSPE_DIRECT_STACK
# ON or OFF overrides the mode's (OFF: the generic way everywhere, to measure what the direct stack saves). OFF drops
# the stack's RAM
xspe_switch(direct-stack VAR XSPE_DIRECT_STACK HLE ON MLE OFF LLE OFF
    DOC "address a well-behaved guest stack directly where the machine declares one (XSPE_MACHINE_STACK_RAM)")
set(xspe_stack_ram_lisp)
if(NOT XSPE_DIRECT_STACK)
    set(XSPE_MACHINE_STACK_RAM)
endif()
foreach(r ${XSPE_MACHINE_STACK_RAM})
    if(NOT r MATCHES "^0x([0-9A-Fa-f]+)\\+0x([0-9A-Fa-f]+)$")
        message(FATAL_ERROR "XSPE_MACHINE_STACK_RAM: ${r} is not 0xBASE+0xSIZE")
    endif()
    list(APPEND xspe_stack_ram_lisp "(#x${CMAKE_MATCH_1} . #x${CMAKE_MATCH_2})")
endforeach()
if(xspe_stack_ram_lisp)
    list(JOIN xspe_stack_ram_lisp " " xspe_stack_ram_lisp)
    set(xspe_stack_ram_lisp "(${xspe_stack_ram_lisp})")
else()
    set(xspe_stack_ram_lisp "nil")
endif()
if(XSPE_HOST_MAP MATCHES "^(flat|r4o28)$")
    set(xspe_host_map_lisp ":${XSPE_HOST_MAP}")
elseif(XSPE_HOST_MAP MATCHES "^xor:([0-9A-Fa-f]+)$")
    set(xspe_host_map_lisp "(:xor #x${CMAKE_MATCH_1})")
else()
    message(FATAL_ERROR "XSPE_HOST_MAP=${XSPE_HOST_MAP}: flat, r4o28 or xor:<hex>")
endif()

# the exceptions to pt-sparse, for each table: the build model's :pt-forms; a name no DEFPT declares stops the
# transpiler (src/core/pt.lisp, PT-FORMS-CHECK)
set(XSPE_PT_FORMS "" CACHE STRING "the page tables whose form is not pt-sparse's: name=fine|sparse;... (src/core/pt.lisp)")
set(xspe_pt_forms_lisp)
foreach(f ${XSPE_PT_FORMS})
    if(NOT f MATCHES "^([a-z0-9-]+)=(fine|sparse)$")
        message(FATAL_ERROR "XSPE_PT_FORMS: ${f} is not name=fine or name=sparse")
    endif()
    list(APPEND xspe_pt_forms_lisp "(${CMAKE_MATCH_1} . :${CMAKE_MATCH_2})")
endforeach()
list(JOIN xspe_pt_forms_lisp " " xspe_pt_forms_lisp)

if(NOT XSPE_GEN_DIR)
    set(XSPE_GEN_DIR ${CMAKE_BINARY_DIR}/gen)
endif()
set(XSPE_BUILD_LISP ${XSPE_GEN_DIR}/build.lisp)
set(xspe_on)
set(xspe_doc)
foreach(s ${XSPE_SWITCHES})
    if(${XSPE_SWITCH_VAR_${s}})
        list(APPEND xspe_on ":${s}")
        set(state on)
    else()
        set(state off)
    endif()
    string(APPEND xspe_doc ";;;;   ${s} (${XSPE_SWITCH_VAR_${s}}) ${state}, from ${XSPE_SWITCH_FROM_${s}}: ${XSPE_SWITCH_DOC_${s}}\n")
endforeach()
list(JOIN xspe_on " " xspe_on)
# the modes the machine has, for the kit's --help (src/run/machine.lisp)
set(xspe_modes_lisp)
foreach(m ${XSPE_MACHINE_MODES})
    list(APPEND xspe_modes_lisp ":${m}")
endforeach()
list(JOIN xspe_modes_lisp " " xspe_modes_lisp)
# the machine's recompiler pairs onto the CPU host, whether or not the interp switch leaves them out, and the
# host: a run's first line says which runs its CPU and why (src/run/machine.lisp, CPU-WORDS)
set(xspe_rec_lisp)
foreach(p ${XSPE_MACHINE_REC_PAIRS})
    list(APPEND xspe_rec_lisp ":${p}")
endforeach()
list(JOIN xspe_rec_lisp " " xspe_rec_lisp)
# the machine's main CPU model, where it names one, and the host: its system and its C compiler with its major
# version, for a window's title, "ps3-cell-hle (50 FPS) - FreeBSD clang 22" (src/run/machine.lisp). The title's
# first part has to show in a title bar cut short: 32 characters at the most with three digits of frames a second
set(xspe_cpu_lisp)
set(xspe_title_head "${xspe_machine_id}-${XSPE_MODE} (999 FPS)")
if(XSPE_MACHINE_CPU)
    set(xspe_cpu_lisp " :cpu :${XSPE_MACHINE_CPU}")
    set(xspe_title_head "${xspe_machine_id}-${XSPE_MACHINE_CPU}-${XSPE_MODE} (999 FPS)")
endif()
string(LENGTH "${xspe_title_head}" xspe_title_length)
if(xspe_title_length GREATER 32)
    message(FATAL_ERROR "the window title's first part, \"${xspe_title_head}\", is ${xspe_title_length} characters: "
        "32 at the most (XSPE_MACHINE_CPU in src/sys/${xspe_machine_path}/machine.cmake is ${XSPE_MACHINE_CPU})")
endif()
if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
    set(xspe_host_cc gcc)
else()
    string(TOLOWER "${CMAKE_C_COMPILER_ID}" xspe_host_cc)
endif()
# with their versions, as a window's title says them after its hyphen: the system's as far as its numbers go
# (a kernel's "6.18.60-gentoo" is 6.18.60), the compiler's whole
string(REGEX MATCH "^[0-9]+(\\.[0-9]+)*" xspe_host_os_version "${CMAKE_SYSTEM_VERSION}")
if(xspe_host_os_version)
    set(xspe_host_words "${CMAKE_SYSTEM_NAME} ${xspe_host_os_version} ${xspe_host_cc} ${CMAKE_C_COMPILER_VERSION}")
else()
    set(xspe_host_words "${CMAKE_SYSTEM_NAME} ${xspe_host_cc} ${CMAKE_C_COMPILER_VERSION}")
endif()
# in a file of its own, loaded with the run interface (src/run/files.cmake): a kept plan search is named by all that
# ctil read before it (docs/ctil.md), and no plan depends on a kernel's or a compiler's version
set(XSPE_HOST_WORDS_LISP ${XSPE_GEN_DIR}/hostwords.lisp)
file(CONFIGURE OUTPUT ${XSPE_HOST_WORDS_LISP} @ONLY CONTENT [[;;;; hostwords.lisp - the host in a window's title (cmake/switch.cmake). GENERATED.
(in-package :core)
(defmodel host-words :role :facts :words "@xspe_host_words@")
]])
# the plan set of the build's kit, beside it: none, until cmake/planset.cmake, which a check of the files alone does not
# read (tools/ci/check-machines.py), says which
if(NOT EXISTS ${XSPE_GEN_DIR}/planset.lisp)
    file(WRITE ${XSPE_GEN_DIR}/planset.lisp "(in-package :core)\n(defmodel plan-set :role :facts :name nil)\n")
endif()
# the A64 system counter's frequency (CNTFRQ_EL0 and the rate of CNTPCT_EL0, src/isa/arm/a64/sys.lisp): a machine
# whose counter is not the Switch's 19.2 MHz sets XSPE_A64_CNTFRQ in its machine.cmake (sys/ounce: 31.25 MHz), the
# build model's :a64-cntfrq
set(xspe_cntfrq_lisp)
if(XSPE_A64_CNTFRQ)
    if(NOT XSPE_A64_CNTFRQ MATCHES "^[1-9][0-9]*$" OR XSPE_A64_CNTFRQ GREATER 4294967295)
        message(FATAL_ERROR "XSPE_A64_CNTFRQ=${XSPE_A64_CNTFRQ}: a frequency in Hz, 1 to 4294967295")
    endif()
    set(xspe_cntfrq_lisp " :a64-cntfrq ${XSPE_A64_CNTFRQ}")
endif()
# the PAC keys an HLE system gives the A64 CPU (src/isa/arm/a64/pauth.lisp): in mle and hle the system is EL1, and it
# gives the values that its EL1 code writes, before EL0 runs. They are constants of the build (the build model's
# :a64-pac-keys and :a64-pac-enable), which the description folds: no run-time read of a key register. A machine
# whose system gives keys declares XSPE_A64_PAC_KEYS in its machine.cmake (sys/ounce), empty by default: no keys,
# and PAuth runs as before (the pointer kept, PACGA's fixed mix). The keys are ten 64-bit values in hex, in the
# order APIAKeyHi_EL1 APIAKeyLo_EL1 APIBKeyHi APIBKeyLo APDAKeyHi APDAKeyLo APDBKeyHi APDBKeyLo APGAKeyHi
# APGAKeyLo; XSPE_A64_PAC_ENABLE is the set of SCTLR_EL1's EnIA EnIB EnDA EnDB that the system sets (PACGA has
# no enable bit). In lle the guest's own EL1 code writes the keys with MSR, so the build gives none.
set(xspe_pac_lisp)
# :guest-space-bits, only in a build whose guest has less than the console's address space (guestspace.cmake): every
# other build's model stays as it was
set(xspe_space_lisp)
if(XSPE_MACHINE_SPACE_LEAST)
    include(${CMAKE_CURRENT_LIST_DIR}/guestspace.cmake)
    set(XSPE_GUEST_SPACE_BITS auto CACHE STRING "the bits of a 64-bit guest's address space: auto, or a number up to 39 (cmake/guestspace.cmake)")
    set(XSPE_HOST_SPACE_BITS auto CACHE STRING "the bits of address space the host gives in one piece: auto (asked of the building system), or a number (cmake/guestspace.cmake)")
    if(XSPE_HOST_SPACE_BITS STREQUAL "auto")
        xspe_host_space(xspe_host_space_bits)
    elseif(XSPE_HOST_SPACE_BITS MATCHES "^[1-9][0-9]*$")
        set(xspe_host_space_bits ${XSPE_HOST_SPACE_BITS})
    else()
        message(FATAL_ERROR "XSPE_HOST_SPACE_BITS=${XSPE_HOST_SPACE_BITS}: auto, or a number of bits")
    endif()
    xspe_guest_space(xspe_space_bits "${XSPE_GUEST_SPACE_BITS}" ${XSPE_MACHINE_SPACE_LEAST} ${xspe_host_space_bits} "${XSPE_PLATFORM}")
    if(xspe_space_bits_error)
        message(FATAL_ERROR "${xspe_space_bits_error}")
    endif()
    if(NOT xspe_space_bits EQUAL XSPE_GUEST_SPACE_FULL)
        message(STATUS "Guest address space: ${xspe_space_bits} bits, ${xspe_space_bits_why}")
        set(xspe_space_lisp "\n  :guest-space-bits ${xspe_space_bits}")
    endif()
endif()
if(XSPE_A64_PAC_KEYS)
    if(XSPE_MODE STREQUAL "lle")
        message(FATAL_ERROR "XSPE_A64_PAC_KEYS: in lle the guest's EL1 code writes the keys (MSR APIAKeyLo_EL1 ..); "
            "the build gives keys only in mle and hle")
    endif()
    list(LENGTH XSPE_A64_PAC_KEYS xspe_pac_n)
    if(NOT xspe_pac_n EQUAL 10)
        message(FATAL_ERROR "XSPE_A64_PAC_KEYS: ${xspe_pac_n} values; ten 64-bit values in hex, "
            "APIAKeyHi_EL1 APIAKeyLo_EL1 .. APGAKeyHi_EL1 APGAKeyLo_EL1")
    endif()
    set(xspe_pac_words)
    foreach(k ${XSPE_A64_PAC_KEYS})
        string(REGEX REPLACE "^0[xX]" "" k "${k}")
        if(NOT k MATCHES "^[0-9a-fA-F]+$")
            message(FATAL_ERROR "XSPE_A64_PAC_KEYS: ${k} is not a value in hex")
        endif()
        string(LENGTH "${k}" xspe_pac_len)
        if(xspe_pac_len GREATER 16)
            message(FATAL_ERROR "XSPE_A64_PAC_KEYS: ${k} has more than 64 bits")
        endif()
        list(APPEND xspe_pac_words "#x${k}")
    endforeach()
    set(xspe_pac_en)
    foreach(e ${XSPE_A64_PAC_ENABLE})
        string(TOLOWER "${e}" e)
        string(REGEX REPLACE "^en" "" e "${e}")
        if(NOT e MATCHES "^(ia|ib|da|db)$")
            message(FATAL_ERROR "XSPE_A64_PAC_ENABLE: ${e}: of EnIA EnIB EnDA EnDB")
        endif()
        list(APPEND xspe_pac_en ":${e}")
    endforeach()
    list(JOIN xspe_pac_words " " xspe_pac_words)
    list(JOIN xspe_pac_en " " xspe_pac_en)
    set(xspe_pac_lisp "\n  :a64-pac-keys (${xspe_pac_words}) :a64-pac-enable (${xspe_pac_en})")
elseif(XSPE_A64_PAC_ENABLE)
    message(FATAL_ERROR "XSPE_A64_PAC_ENABLE without XSPE_A64_PAC_KEYS: an enable bit needs its key")
endif()
# the input host and the platform, for the input paths' solver (src/lib/hidpath.lisp, docs/hid.md): what the host
# delivers, and whether the pad script's layer is there (unix and win32 read files; dos does not)
set(XSPE_HID_PATHS "" CACHE STRING
    "input paths forced for this build, device=path;... (keyboard=event, keyboard=direct, pad=struct: src/lib/hidpath.lisp)")
set(xspe_hid_paths_lisp)
foreach(p ${XSPE_HID_PATHS})
    if(NOT p MATCHES "^(keyboard|pad|pointer)=(struct|event|direct)$")
        message(FATAL_ERROR "XSPE_HID_PATHS: ${p} is not device=path (keyboard, pad, pointer; struct, event, direct)")
    endif()
    list(APPEND xspe_hid_paths_lisp "(:${CMAKE_MATCH_1} . :${CMAKE_MATCH_2})")
endforeach()
list(JOIN xspe_hid_paths_lisp " " xspe_hid_paths_lisp)
if(XSPE_PLATFORM)
    set(xspe_platform_lisp ${XSPE_PLATFORM})
else()
    set(xspe_platform_lisp unix)
endif()
if(XSPE_PLATFORM STREQUAL "dos")
    set(xspe_os_lisp dos)
elseif(XSPE_ON_WINDOWS)
    set(xspe_os_lisp win32)
elseif(XSPE_PLATFORM STREQUAL "lv2")
    set(xspe_os_lisp lv2)
else()
    set(xspe_os_lisp unix)
endif()
string(CONCAT xspe_build_text
    ";;;; build.lisp - this build's switches (generated by cmake/switch.cmake, do not edit).\n"
    ";;;; SPDX-License-Identifier: GPL-3.0-or-later\n"
    ";;;;\n"
    ";;;; docs/design.md, \"Build switches\". Machine ${xspe_machine_path}, mode ${XSPE_MODE}:\n"
    "${xspe_doc}"
    "\n(in-package :core)\n\n"
    "(defmodel build :family build :role :build :machine :${xspe_machine_id}${xspe_cpu_lisp} :mode :${XSPE_MODE} :modes (${xspe_modes_lisp})\n"
    "  :rec (${xspe_rec_lisp}) :rec-host :${XSPE_HOST}\n"
    "  :host-map ${xspe_host_map_lisp} :mem-size ${xspe_mem_size} :mem-regions ${xspe_mem_regions_lisp}${xspe_code_size_lisp}\n"
    "  :net-sockets ${XSPE_MACHINE_NET_SOCKETS} :rt-targets ${XSPE_MACHINE_RT_TARGETS} :display-fourcc ${xspe_display_fourcc}\n"
    "  :abi ${xspe_abi_lisp} :stack-ram ${xspe_stack_ram_lisp}\n"
    "  :platform :${xspe_platform_lisp} :os :${xspe_os_lisp} :input-host :${XSPE_INPUT_HOST_IS} :hid-paths (${xspe_hid_paths_lisp})\n"
    "  :pt-forms (${xspe_pt_forms_lisp})${xspe_cntfrq_lisp}${xspe_pac_lisp}${xspe_space_lisp}\n"
    "  :features (${xspe_on}))\n")
# rewritten only when it changes, so that a reconfigure does not retranspile
file(WRITE ${XSPE_BUILD_LISP}.new "${xspe_build_text}")
configure_file(${XSPE_BUILD_LISP}.new ${XSPE_BUILD_LISP} COPYONLY)
get_property(xspe_switches_reported GLOBAL PROPERTY XSPE_SWITCHES_REPORTED)
if(NOT xspe_switches_reported)
    set_property(GLOBAL PROPERTY XSPE_SWITCHES_REPORTED TRUE)
    message(STATUS "Build switches: machine ${XSPE_MACHINE}, mode ${XSPE_MODE}, on: ${xspe_on}")
    string(REPLACE ";" " " xspe_cpu_pairs "${XSPE_MACHINE_REC_PAIRS}")
    if(NOT XSPE_MACHINE_INTERP)
        set(xspe_cpu_is "recompiled by ${xspe_cpu_pairs}")
    elseif(NOT XSPE_MACHINE_REC_PAIRS)
        set(xspe_cpu_is "interpreted: no recompiler onto ${XSPE_HOST}")
        if(XSPE_MACHINE_NO_REC_WHY)
            string(APPEND xspe_cpu_is ", for ${XSPE_MACHINE_NO_REC_WHY}")
        endif()
    elseif(XSPE_MACHINE_REC_ON_REQUEST_${XSPE_HOST})
        set(xspe_cpu_is "interpreted: ${xspe_cpu_pairs} only with -DXSPE_MACHINE_INTERP=OFF: ${XSPE_MACHINE_REC_ON_REQUEST_${XSPE_HOST}}")
    else()
        set(xspe_cpu_is "interpreted: ${xspe_cpu_pairs} left out")
    endif()
    message(STATUS "Guest CPU: ${xspe_cpu_is} (interp, from ${XSPE_SWITCH_FROM_interp})")
    if(XSPE_REC_SPU)
        message(STATUS "Cell's SPUs: code for them by ${XSPE_MACHINE_REC_SPU} (rec-spu, from ${XSPE_SWITCH_FROM_rec-spu})")
    elseif(XSPE_PLATFORM STREQUAL "lv2" AND XSPE_MACHINE_REC_SPU)
        message(STATUS "Cell's SPUs: no code for them, ${XSPE_MACHINE_REC_SPU} left out (rec-spu, from ${XSPE_SWITCH_FROM_rec-spu})")
    endif()
    if(XSPE_PT_SPARSE)
        set(xspe_pt_default sparse)
    else()
        set(xspe_pt_default fine)
    endif()
    if(XSPE_PT_FORMS)
        message(STATUS "Page tables: ${xspe_pt_default} (pt-sparse, from ${XSPE_SWITCH_FROM_pt-sparse}), but ${XSPE_PT_FORMS}")
    else()
        message(STATUS "Page tables: ${xspe_pt_default} (pt-sparse, from ${XSPE_SWITCH_FROM_pt-sparse})")
    endif()
    message(STATUS "isel superopt engines: ${XSPE_ISEL_SUPEROPT} (XSPE_ISEL_SUPEROPT, from ${XSPE_SWITCH_FROM_isel-superopt})")
endif()
