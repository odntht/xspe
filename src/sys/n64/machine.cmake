# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo 64: the VR4300 (src/isa/mips, model vr4300), the RCP's
# signal processor (the same ISA, model rsp) and display processor
# (src/isa/rdp); the hardware around them (src/sys/n64/files.cmake,
# README.md). The VR4300 runs in recompiled blocks by default
# (src/rec/mips.lisp, with mipsx86m.lisp's map on x86-64 and
# mipsi386m.lisp's on IA-32; --interp or the interp switch interprets
# it), the RSP in recompiled blocks on x86-64 (src/rec/n64x86.lisp,
# src/isel/mipsx86.lisp's "rspx86") and in its interpreter elsewhere;
# every CPU access goes through the N64's
# memory map with a physical address (the mips-bus switch,
# src/isa/mips/bus.lisp); the presenter (src/present) shows the VI's
# picture (present.lisp, show.lisp).
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Nintendo 64")
set(XSPE_MACHINE_MAKER "Nintendo")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS mips rdp)
xspe_machine_models(mips vr4300 rsp REQUIRE vr4300 rsp)
# the guest whose recompiler runs the VR4300 (cmake/switch.cmake): src/rec/mips<host>.lisp
set(XSPE_MACHINE_REC mips)
# the RSP runs in its own recompiled blocks alongside the VR4300 where the host has glue and an auto pair for it
# (src/rec/n64x86.lisp, src/isel/mipsx86.lisp's "rspx86")
set(XSPE_MACHINE_REC_MODELS rsp)
# hle (the default): the boot ROM skipped, the cartridge's IPL3 run from
# DMEM; lle: also what only the boot ROM and test programs see, and --pif
# (src/sys/n64/README.md, "HLE and LLE"). The HLE's own area: the graphics
# microcode in HLE (src/sys/n64/gfx, the n64-gfx switch).
set(XSPE_MACHINE_MODES hle lle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the VR4300
set(XSPE_MACHINE_CPU vr4300)
set(XSPE_MACHINE_AREAS sys/n64/gfx)
set(XSPE_MACHINE_HLE_AREAS sys/n64/gfx)
# switches: the CPU's accesses through the memory map
set(XSPE_MIPS_BUS ON)
# the RSP on a host thread of its own, unless a run is --deterministic (src/sys/n64/rspthr.lisp, src/core/sched's
# units); off on MS-DOS, which has none
set(XSPE_THREADS_HOST ON)
# the RDP's drawing goes to the Voodoo2 (the voodoo switch, src/isel/rdpvd.lisp) in an hle build on
# MS-DOS, where the card is the display. Elsewhere the RDP's own rasteriser draws: without a card the
# pair runs on the reference Voodoo, slower than the rasteriser and with other pixels.
# -DXSPE_VOODOO_GPU=ON|OFF decides in any build; lle keeps the rasteriser.
if(XSPE_PLATFORM STREQUAL "dos" AND NOT XSPE_MODE STREQUAL "lle")
    set(XSPE_VOODOO_GPU ON)
endif()
# the GPU hosts it is described for: Vulkan, and the Voodoo (its pictures and draws through
# the presenter's planner, src/present/vd*.lisp); and the CPU, as its picture is one that the
# CPU's presenter shows (show.lisp's PRESENT-PICTURE, swframe.lisp): so also an Adreno through
# KGSL, whose presenter is the CPU's with a copy by its 2D engine (cmake/gpudefault.cmake), first
# under auto where the device has one
set(XSPE_MACHINE_GPUS vk mtl voodoo sw)
# the binary only: the picture shown through the presenter, the entry
# (on MS-DOS with no presenter, XSPE_PLATFORM=dos and XSPE_GPU=vk: on the Voodoo2 instead, showvd.lisp)
if(XSPE_PLATFORM STREQUAL "dos" AND NOT XSPE_GPU STREQUAL "voodoo")
    set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/showvd.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
else()
    set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
endif()
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI mips-o32)
