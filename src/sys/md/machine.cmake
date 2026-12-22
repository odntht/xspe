# SPDX-License-Identifier: GPL-3.0-or-later
# The Sega Mega Drive / Genesis (src/sys/md/README.md): its CPU is a 68000 (src/isa/m68k as a guest, the model
# m68000), run in recompiled blocks on x86-64 (src/rec/m68kx86.lisp, md.lisp; --interp or -DXSPE_MACHINE_INTERP=ON
# interprets it), every access of it through the machine's memory map (the m68k-bus switch, src/isa/m68k/bus.lisp,
# src/sys/md/mem.lisp), which moves the clock and the VDP's lines. The Z80 (src/isa/z80) runs interpreted.
#
# The console has no firmware the games call (a TMSS console's boot ROM only shows a licence screen): the machine
# starts the cartridge as the 68000's reset does. Its one mode is hle.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Sega Mega Drive / Genesis")
set(XSPE_MACHINE_MAKER "Sega")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS m68k z80)
xspe_machine_models(m68k m68000 REQUIRE m68000)
set(XSPE_MACHINE_REC m68k)
set(XSPE_M68K_BUS ON)
# the PSG inside its VDP: the shared device with the noise register of Sega's chip
set(XSPE_MACHINE_BASE dev/audio/sn76489)
set(XSPE_SN76489_MODEL segapsg)
set(XSPE_MACHINE_MODES hle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake)
set(XSPE_MACHINE_CPU m68000)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# its programs follow no calling convention (hand-written assembly): src/core/abi.lisp's none, no facts
set(XSPE_MACHINE_ABI none)
