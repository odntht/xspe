# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo DS (README.md): its ARM9 is an ARM946E-S running ARMv5TE's A32 and T16 (src/isa/a32 as a guest,
# the model arm946e, recompiled to x86-64 by default, the pair a32x86; -DXSPE_MACHINE_INTERP=ON or --interp
# interprets), every access of it through the DS's memory map (the
# a32-bus switch, src/isa/a32/bus.lisp, src/sys/nds/bus.lisp). The machine's own area (src/sys/nds: the card
# image's loader, the board: memory, VRAM banks, I/O, DMA, timers, the divider and the square root, the IPC
# FIFO, the card slot, the LCD's timing; the direct boot; the run loop) depends on neither of its two other areas
# (docs/design.md, "Build switches"): sys/nds/bios, both BIOSes' calls and interrupt vectors, a system service (the
# services switch: XSPE_MODE=hle and mle), and sys/nds/arm7, an SDK card's ARM7 program answered over the IPC FIFO
# in its place (the firmware, the clock, the touch screen, the power chip, the microphone, the save memory, the
# sound driver; the hle switch: XSPE_MODE=hle, the default). In mle every card's own ARM7 program runs.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Nintendo DS")
set(XSPE_MACHINE_MAKER "Nintendo")
set(XSPE_MACHINE_KIND handheld)
set(XSPE_GUESTS arm ndsgx nds2d)
set(XSPE_ARM_MODES a32)
# the guest whose recompiler runs the ARM9 (cmake/switch.cmake): A32's, src/rec/a32<host>.lisp, its plans the ARM9's
# model's (the first of XSPE_A32_MODELS); the ARM7's program, when it runs, is interpreted
set(XSPE_MACHINE_REC a32)
# onto PowerPC the interpreter is the default, and why (cmake/switch.cmake)
set(XSPE_MACHINE_REC_ON_REQUEST_ppc "it has not run on a PowerPC machine yet")
set(XSPE_A32_BUS ON)
# the DS's ARM9: ARMv5TE, the ARM946E-S with its CP15 (src/isa/a32/model/arm946e.lisp), unless the user's
# -DXSPE_A32_MODELS says otherwise; then its ARM7: ARMv4T, the ARM7TDMI (model/arm7tdmi.lisp), which runs a card's
# own ARM7 program (arm7cpu.lisp: ARM-STEP-OF). The ARM9's model comes first: it keeps the ISAs' names
# (cmake/models.cmake), which the board's ARM9 code uses.
if(NOT DEFINED CACHE{XSPE_A32_MODELS})
    set(XSPE_A32_MODELS arm946e arm7tdmi CACHE STRING "AArch32 CPU models: src/isa/arm/a32/model/<model>.lisp, a list (cmake/models.cmake)")
endif()
xspe_isa_old_model(a32 XSPE_A32_MODEL)
list(GET XSPE_A32_MODELS 0 xspe_nds_arm9)
string(REPLACE ";" " " xspe_nds_models "${XSPE_A32_MODELS}")
if(xspe_nds_arm9 STREQUAL "arm7tdmi" OR NOT arm7tdmi IN_LIST XSPE_A32_MODELS)
    message(FATAL_ERROR "XSPE_A32_MODELS=${xspe_nds_models}: the DS needs its ARM9's model first and arm7tdmi, its "
        "ARM7's, after it (-DXSPE_A32_MODELS=\"arm946e;arm7tdmi\")")
endif()
set(XSPE_MACHINE_MODES hle mle lle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the ARM9's model
list(GET XSPE_A32_MODELS 0 XSPE_MACHINE_CPU)
set(XSPE_MACHINE_AREAS sys/nds/bios sys/nds/arm7)
set(XSPE_MACHINE_SERVICE_AREAS sys/nds/bios)
set(XSPE_MACHINE_HLE_AREAS sys/nds/arm7)
set(XSPE_MACHINE_ABI aapcs32)
# the binary only: the entry
# the GPU hosts it is described for: Vulkan, and the Voodoo (its pictures and draws through
# the presenter's planner, src/present/vd*.lisp)
set(XSPE_MACHINE_GPUS vk mtl voodoo)
# its two screens, the top and the bottom (the touch screen): a window each with XSPE_WINDOW_MUX (cmake/switch.cmake)
set(XSPE_MACHINE_SCREENS 2)
# where they are in the machine's picture (gpushow.lisp: 256 x 384, the top screen above), x,y,w,h a screen: the
# native layout, which the window host's layout keeps when it fits as well as any other (docs/window.md, "Layout")
set(XSPE_MACHINE_SCREEN_RECTS "0,0,256,192;0,192,256,192")
# the area the DS shares with the GBA (src/sys/gbads), before the machine's own files, with the DS's
# parameters of it; its run interface's functions after the machine's entry
set(XSPE_MACHINE_BASE sys/gbads)
set(XSPE_GBADS_PARAMS ${CMAKE_CURRENT_LIST_DIR}/base.lisp)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/gpushow.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../gbads/runmain.lisp)
