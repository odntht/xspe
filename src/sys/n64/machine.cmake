# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo 64: the VR4300 (src/isa/mips, model vr4300), the RCP's
# signal processor (the same ISA, model rsp) and display processor
# (src/isa/rdp); the hardware around them (src/sys/n64/files.cmake,
# README.md). The VR4300 runs in recompiled blocks by default
# (src/rec/mips.lisp, with mipsx86m.lisp's map on x86-64 and
# mipsi386m.lisp's on IA-32; --interp or the interp switch interprets
# it), the RSP in its
# interpreter; every CPU access goes through the N64's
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
# hle (the default): the boot ROM skipped, the cartridge's IPL3 run from
# DMEM; lle: also what only the boot ROM and test programs see, and --pif
# (src/sys/n64/README.md, "HLE and LLE"). The HLE's own area: the graphics
# microcode in HLE (src/sys/n64/gfx, the n64-gfx switch).
set(XSPE_MACHINE_MODES hle lle)
if(XSPE_MODE STREQUAL "lle")
    set(XSPE_MACHINE_REC)
    set(XSPE_MACHINE_NO_REC_WHY "in lle the VR4300 loads, stores and fetches through its caches and has a pc of 64 bits "
        "(src/isa/mips/cache4k.lisp, state.lisp), while a block reads RDRAM itself and its pc has 32 bits")
    list(JOIN XSPE_MACHINE_NO_REC_WHY "" XSPE_MACHINE_NO_REC_WHY)
endif()
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the VR4300
set(XSPE_MACHINE_CPU vr4300)
set(XSPE_MACHINE_AREAS sys/n64/gfx)
set(XSPE_MACHINE_HLE_AREAS sys/n64/gfx)
# switches: the CPU's accesses through the memory map
set(XSPE_MIPS_BUS ON)
# the RSP on a host thread of its own, unless a run is --deterministic (src/sys/n64/rspthr.lisp, src/core/sched's
# units); off on MS-DOS, which has none
set(XSPE_THREADS_HOST ON)
# the RDP's drawing goes to the Voodoo2 (the voodoo switch, src/present/vdgfx.lisp + src/sys/n64/rdppair.lisp) in an hle build on
# MS-DOS, where the card is the display. Elsewhere the RDP's own rasteriser draws: without a card the
# pair runs on the reference Voodoo, slower than the rasteriser and with other pixels.
# -DXSPE_VOODOO_GPU=ON|OFF decides in any build; lle keeps the rasteriser.
if(XSPE_PLATFORM STREQUAL "dos" AND NOT XSPE_MODE STREQUAL "lle")
    set(XSPE_VOODOO_GPU ON)
endif()
# for a host that gives guest memory a window of addresses and puts RAM behind the parts the machine uses alone
# (cmake/lv2plat.cmake): the window; and the parts, 0xOFFSET+MIB each: RDRAM, the RSP's memories, the machine's own
# (README.md, "Memory"), a cartridge of up to 64 MiB, the PIF's, staging's start (src/lib/util.lisp)
set(XSPE_MACHINE_MEM_WINDOW 1073741824)
set(XSPE_MACHINE_MEM_PARTS 0x00000000+8 0x04000000+1 0x05000000+5 0x10000000+64 0x1FC00000+1 0x20000000+2)
# the RSP's code for one of the Cell's SPUs, beside the CPU host's: its glue there (the switch rec-spu, src/rec/files.cmake)
set(XSPE_MACHINE_REC_SPU rspspu)
# with it: on LV2, behind the host functions in Lisp (cmake/lv2plat.cmake), the RSP on an SPU by these programs; and the
# room for them behind the RSP's memories, 172 KiB each (cmake/switch.cmake takes both over)
set(XSPE_MACHINE_REC_SPU_LV2_LISP ${CMAKE_CURRENT_LIST_DIR}/rspspu.lisp)
list(TRANSFORM XSPE_MACHINE_MEM_PARTS REPLACE "^0x04000000\\+1$" "0x04000000+8" OUTPUT_VARIABLE XSPE_MACHINE_REC_SPU_MEM_PARTS)
# the GPU hosts it is described for: Vulkan, and the Voodoo (its pictures and draws through
# the presenter's planner, src/present/vd*.lisp); and the CPU, as its picture is one that the
# CPU's presenter shows (show.lisp's PRESENT-PICTURE, swframe.lisp): so also an Adreno through
# KGSL, whose presenter is the CPU's with a copy by its 2D engine (cmake/gpudefault.cmake), first
# under auto where the device has one
set(XSPE_MACHINE_GPUS vk mtl voodoo sw)
# the RDP's pixel, its rules as loops over a line (src/isa/rdp/line.lisp)
set(XSPE_MACHINE_LOOPS rdp:rdp-loops:src/isa/rdp/loops.lisp)
# the binary only: the picture shown through the presenter, the entry
# (on MS-DOS without XSPE_GPU=voodoo, src/present/vddisp.lisp routes DEFINE-PICTURE-SHOW to the Voodoo2 LFB)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI mips-o32)
