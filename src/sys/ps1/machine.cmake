# SPDX-License-Identifier: GPL-3.0-or-later
# The PlayStation (PS1): the R3000A (src/isa/mips, model r3000a) and its
# GTE, the GPU (src/isa/psxgpu); the hardware around them
# (src/sys/ps1/files.cmake), the HLE BIOS (sys/ps1/bios). The R3000A runs
# in recompiled blocks on x86-64 by default (src/rec/mips.lisp and
# ps1.lisp, mipsx86m.lisp's map; --interp or the interp switch interprets
# it; IA-32 has no map for it: interpreted), the GPU in its interpreter;
# every CPU access goes through the PS1's memory map (the mips-bus
# switch, src/isa/mips/bus.lisp); the presenter (src/present) draws its
# GPU's primitives and shows its display area (present.lisp).
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "PlayStation")
set(XSPE_MACHINE_MAKER "Sony")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS mips psxgpu)
# the guest whose recompiler runs the R3000A (cmake/switch.cmake, cmake/recpairs.cmake)
set(XSPE_MACHINE_REC mips)
# onto PowerPC the interpreter is the default, and why (cmake/switch.cmake)
set(XSPE_MACHINE_REC_ON_REQUEST_ppc "it has not run on a PowerPC machine yet")
# high-level emulated only: its BIOS is HLE (cmake/switch.cmake)
set(XSPE_MACHINE_MODES hle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the R3000A
set(XSPE_MACHINE_CPU r3000a)
# switches: the CPU's accesses through the memory map
set(XSPE_MIPS_BUS ON)
# the root counters, a bank of the shared description (src/dev/timer/rcnt); the
# SPU's voices, a bank of the sound chips' (src/dev/audio/spu)
set(XSPE_MACHINE_BASE dev/timer/rcnt dev/audio/spu)
set(XSPE_MACHINE_AREAS sys/ps1/bios)
set(XSPE_MACHINE_HLE_AREAS sys/ps1/bios)
# the binary only: the picture shown through the presenter, the entry
# the GPU hosts it is described for: Vulkan, the Voodoo (its pictures and draws through
# the presenter's planner, src/present/vd*.lisp), and the 3DS's PICA200 (src/present/pc*.lisp)
set(XSPE_MACHINE_PIXELS psxgpu:px)
set(XSPE_MACHINE_LOOPS psxgpu:px-loops:src/isa/psxgpu/loops.lisp)
set(XSPE_MACHINE_GPUS vk mtl voodoo pica)
# the GPU's pixels in lines, by the loops that the kit's build writes; the picture shown; the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/../../isa/psxgpu/line.lisp ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# for a host that gives guest memory a window of addresses and puts RAM behind the parts the machine uses alone
# (cmake/lv2plat.cmake), 0xOFFSET+MIB each: the RAM and its mirrors, the scratchpad and the registers, the BIOS's,
# staging's start (src/lib/util.lisp). The GPU's memory is no part of guest memory
set(XSPE_MACHINE_MEM_PARTS 0x00000000+8 0x1F800000+1 0x1FC00000+1 0x20000000+8)
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI mips-o32)
# the RAM a well-behaved stack lives in, mapped directly: RAM's first 2 MiB through KUSEG, KSEG0 and KSEG1
# (docs/relaxations.md, "The guest stack is always ours"; src/rec/ps1.lisp)
set(XSPE_MACHINE_STACK_RAM 0x00000000+0x200000 0x80000000+0x200000 0xA0000000+0x200000)
