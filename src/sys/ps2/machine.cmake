# SPDX-License-Identifier: GPL-3.0-or-later
# The PlayStation 2: the Emotion Engine's R5900 core (MIPS, model r5900),
# its vector units (src/isa/vu), the GS (src/isa/gs); the EE kernel and the
# IOP's modules as HLE (src/sys/ps2/README.md). The R5900 is recompiled on
# x86-64 by default (src/rec/mips.lisp and ps2.lisp, mipsx86m.lisp's map;
# --interp or the interp switch interprets it; IA-32 has no map for it);
# the IOP's R3000A, the vector units and the GS are interpreted.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "PlayStation 2")
set(XSPE_MACHINE_MAKER "Sony")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS mips gs vu)
# high-level emulated only: the EE kernel and the IOP's modules are HLE, in
# src/sys/ps2 itself for now (not yet an area of their own, so not in
# XSPE_MACHINE_HLE_AREAS)
set(XSPE_MACHINE_MODES hle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the EE's R5900
set(XSPE_MACHINE_CPU r5900)
set(XSPE_MACHINE_ABI mips-eabi64)
# the guest whose recompiler runs the R5900 (cmake/switch.cmake, cmake/recpairs.cmake)
set(XSPE_MACHINE_REC mips)
# onto PowerPC the interpreter is the default, and why (cmake/switch.cmake)
set(XSPE_MACHINE_REC_ON_REQUEST_ppc "it has not run on a PowerPC machine yet")
set(XSPE_MACHINE_AREAS)
# the EE's loads, stores and fetches go through its memory map (mem.lisp
# defines src/isa/mips/bus.lisp's functions again); the presenter
# (src/present) shows the GS's picture (present.lisp)
set(XSPE_MIPS_BUS ON)
# the IOP's root counters, a bank of the shared description (src/dev/timer/rcnt); the
# SPU2 (src/dev/audio/spu2), its voices two banks of the sound chips' (src/dev/audio/spu); the
# USB host controller (src/dev/usb/ohci, on the baseline device src/dev/dev)
set(XSPE_MACHINE_BASE dev/timer/rcnt dev/audio/spu dev/audio/spu2 dev/dev dev/usb/ohci)
# the binary only: the picture shown through the presenter, the entry
set(XSPE_MACHINE_GPUS vk mtl)
if(XSPE_GPU_HAS_RASTER)
    set(xspe_ps2_show ${CMAKE_CURRENT_LIST_DIR}/show.lisp)
else()
    set(xspe_ps2_show ${CMAKE_CURRENT_LIST_DIR}/showgen.lisp)
endif()
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/video.lisp ${xspe_ps2_show} ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
