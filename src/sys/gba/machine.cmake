# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo Game Boy Advance (README.md): its CPU is an ARM7TDMI running ARMv4T's A32 and T16 (src/isa/a32 as a
# guest, the model arm7tdmi, recompiled to x86-64 by default, the pair a32x86; -DXSPE_MACHINE_INTERP=ON or --interp
# interprets), every access of it through the GBA's memory map (the
# a32-bus switch, src/isa/a32/bus.lisp, src/sys/gba/bus.lisp), which counts each access's cycles. The machine's own
# area (src/sys/gba: the cartridge's loader, the board: memory, registers, interrupts, the LCD's timing, the keypad;
# the BIOS's boot state; the run loop) depends on no HLE. Its HLE is one area (docs/design.md, "Build switches"), in
# the build with the hle switch on (XSPE_MODE=hle, the default and only mode now): sys/gba/bios, the BIOS's
# interrupt entry and its software interrupts. No BIOS image runs.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Game Boy Advance")
set(XSPE_MACHINE_MAKER "Nintendo")
set(XSPE_MACHINE_KIND handheld)
set(XSPE_GUESTS arm nds2d)
set(XSPE_ARM_MODES a32)
# the guest whose recompiler runs the CPU (cmake/switch.cmake): A32's, src/rec/a32<host>.lisp
set(XSPE_MACHINE_REC a32)
# onto PowerPC the interpreter is the default, and why (cmake/switch.cmake)
set(XSPE_MACHINE_REC_ON_REQUEST_ppc "11 % slower than interpreted on a PS3 in heavy frames (#3927)")
set(XSPE_A32_BUS ON)
# and the CPU's internal cycles and its branches' refill, in every mode: a program races the picture's lines
set(XSPE_A32_CYCLES ON)
# the GBA's CPU: ARMv4T, the ARM7TDMI (src/isa/a32/model/arm7tdmi.lisp), unless the user's -DXSPE_A32_MODELS says
# otherwise
if(NOT DEFINED CACHE{XSPE_A32_MODELS})
    set(XSPE_A32_MODELS arm7tdmi CACHE STRING "AArch32 CPU models: src/isa/arm/a32/model/<model>.lisp, a list (cmake/models.cmake)")
endif()
xspe_isa_old_model(a32 XSPE_A32_MODEL)
set(XSPE_MACHINE_MODES hle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake)
list(GET XSPE_A32_MODELS 0 XSPE_MACHINE_CPU)
set(XSPE_MACHINE_AREAS sys/gba/bios)
set(XSPE_MACHINE_HLE_AREAS sys/gba/bios)
set(XSPE_MACHINE_ABI aapcs32)
# for a host that gives guest memory a window of addresses and puts RAM behind the parts the machine uses alone
# (cmake/lv2plat.cmake): the window, which holds the machine's addresses and, in its top sixteenth, staging
# (src/lib/util.lisp); and the parts, 0xOFFSET+MIB each: params.lisp's areas, the cartridge's 32 MiB, staging's start
set(XSPE_MACHINE_MEM_WINDOW 268435456)
set(XSPE_MACHINE_MEM_PARTS 0x00000000+1 0x02000000+1 0x03000000+1 0x05000000+1 0x06000000+1 0x07000000+1
    0x08000000+32 0x0E000000+1 0x0F000000+2)
# the binary only: the screen through the presenter, the entry
# the area the GBA shares with the DS (src/sys/gbads), before the machine's own files, with the GBA's
# parameters of it; its run interface's functions after the machine's entry. The Game Boy's four sound
# channels before it, shared with the Game Boy (src/dev/audio/psg)
set(XSPE_MACHINE_BASE dev/audio/psg sys/gbads)
set(XSPE_GBADS_PARAMS ${CMAKE_CURRENT_LIST_DIR}/base.lisp)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/gpushow.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../gbads/runmain.lisp)
