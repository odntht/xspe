# SPDX-License-Identifier: GPL-3.0-or-later
# The Atari 2600 (Video Computer System, src/sys/a2600/README.md): the MOS 6507
# (src/isa/m6502, model mos6507: 13 address lines, no interrupts), the TIA
# (picture and sound) and the 6532 RIOT (RAM, ports, timer), raced cycle by
# cycle: the TIA's colour clock divided by three is the CPU's clock
# (src/sys/a2600/tia.lisp, riot.lisp, mem.lisp).
#
# The machine has no firmware and no services: the cartridge is the program,
# and hle, mle and lle are therefore the same machine. The three modes are
# listed, with no area to add or to leave out in any of them; the build
# switches (cmake/switch.cmake) put nothing of the machine's in or out.
#
# The 6507 runs in its interpreter (the interp switch: no 6502 -> x86-64
# recompiler yet) and every bus cycle goes through the machine's memory map
# (XSPE_M6502_BUS, src/isa/m6502/bus.lisp), which is where the devices are
# stepped: the TIA three colour clocks a cycle, the RIOT one.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Atari 2600")
set(XSPE_MACHINE_MAKER "Atari")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS m6502)
xspe_machine_models(m6502 mos6507 REQUIRE mos6507)
set(XSPE_MACHINE_MODES hle mle lle)
set(XSPE_M6502_BUS ON)
# the TIA's two sound channels
set(XSPE_MACHINE_BASE dev/audio/tiasound)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# its programs follow no calling convention (hand-written assembly): src/core/abi.lisp's none, no facts
set(XSPE_MACHINE_ABI none)
