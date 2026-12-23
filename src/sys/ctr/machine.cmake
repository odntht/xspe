# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo 3DS (README.md): its application CPU is the ARM11 MPCore running A32, T32 and T16 (src/isa/a32 as
# a guest, recompiled to x86-64 by default, the pair a32x86; -DXSPE_MACHINE_INTERP=ON or --interp interprets). The machine's own area (src/sys/ctr: the memory map and FCRAM's pages, the loader of CIA,
# NCSD, NCCH and 3DSX, the CPU's run loop, the GPU: src/isa/pica as a guest, drawn by the pair src/isel/picavk.lisp) has no family to share with;
# Horizon's kernel and its services (the SVCs, threads, handles, the IPC and the system's services) are an area
# of their own, sys/ctr/kernel: an HLE area (docs/design.md, "Build switches"), in the build with the hle switch
# on (XSPE_MODE=hle, the default). XSPE_MODE=lle leaves it out: the machine loads the program and runs it raw,
# up to its first SVC.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Nintendo 3DS")
set(XSPE_MACHINE_MAKER "Nintendo")
set(XSPE_MACHINE_KIND handheld)
set(XSPE_GUESTS arm pica)
set(XSPE_ARM_MODES a32)
# the guest whose recompiler runs the CPU (cmake/switch.cmake): A32's, src/rec/a32<host>.lisp
set(XSPE_MACHINE_REC a32)
# onto PowerPC the interpreter is the default, and why (cmake/switch.cmake)
set(XSPE_MACHINE_REC_ON_REQUEST_ppc "it has not run on a PowerPC machine yet")
set(XSPE_MACHINE_MODES hle lle)
# the CPU model: the ARM11 MPCore's ARMv6K with VFPv2 and its CP15 (src/isa/a32/model/arm11.lisp)
# in HLE; LLE adds the ARM946E-S, CEVA XpertTeak DSP, and reusable src/dev peripherals
if(XSPE_MODE STREQUAL "lle")
    set(XSPE_MACHINE_REC)
    list(APPEND XSPE_GUESTS ceva)
    set(XSPE_A32_BUS ON)
    if(DEFINED CACHE{XSPE_A32_MODELS} AND "$CACHE{XSPE_A32_MODELS}" STREQUAL "arm11")
        unset(XSPE_A32_MODELS CACHE)
    endif()
    if(NOT DEFINED CACHE{XSPE_A32_MODELS})
        set(XSPE_A32_MODELS arm11 arm946e CACHE STRING "AArch32 CPU models: src/isa/arm/a32/model/<model>.lisp, a list (cmake/models.cmake)")
    endif()
    set(XSPE_MACHINE_DEVICE_AREAS dev/dev dev/irq/gic dev/bus/i2c dev/storage/blk dev/storage/sdcard dev/storage/sdhci dev/timer/rtc sys/ctr/lle)
else()
    if(NOT DEFINED CACHE{XSPE_A32_MODELS})
        set(XSPE_A32_MODELS arm11 CACHE STRING "AArch32 CPU models: src/isa/arm/a32/model/<model>.lisp, a list (cmake/models.cmake)")
    endif()
endif()
xspe_isa_old_model(a32 XSPE_A32_MODEL)
# its two screens, the top (stereoscopic, one eye shown) and the bottom (the touch screen): a window each with
# XSPE_WINDOW_MUX (cmake/switch.cmake)
set(XSPE_MACHINE_SCREENS 2)
# where they are in the machine's picture (gpulcd.lisp: 400 x 480, the bottom screen centred below the top one),
# x,y,w,h a screen: the native layout (docs/window.md, "Layout")
set(XSPE_MACHINE_SCREEN_RECTS "0,0,400,240;40,240,320,240")
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the ARM11's model
list(GET XSPE_A32_MODELS 0 XSPE_MACHINE_CPU)
# the network state's sockets (src/lib/net.lisp): soc:U's descriptors, 1 to 32, 32
set(XSPE_MACHINE_NET_SOCKETS 32)
set(XSPE_MACHINE_AREAS sys/ctr/kernel)
set(XSPE_MACHINE_HLE_AREAS sys/ctr/kernel)
# the binary only: the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI aapcs32)
