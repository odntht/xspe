# SPDX-License-Identifier: GPL-3.0-or-later
# The PlayStation Vita (README.md): its CPU is a Cortex-A9 running A32, T32 and T16 (src/isa/a32 as a guest,
# recompiled to x86-64 by default, the pair a32x86: src/isel/a32x86*.lisp, src/rec/a32x86*.lisp, an instruction
# with no plan through its interpreter; -DXSPE_MACHINE_INTERP=ON or --interp interprets). The machine's own area
# (src/sys/vita: the memory map, the loader of SELF and SCE ELF modules, the CPU's run loop, the display) has no
# family to share with; its HLE (the OS's libraries by NID, the kernel's threads, files, the system's services)
# is an area of its own, sys/vita/hle: an HLE area (docs/design.md, "Build switches"), in the build with the hle
# switch on (XSPE_MODE=hle, the default).
# XSPE_MODE=lle leaves it out: the machine loads the game and runs it raw, every import of the system unresolved.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "PlayStation Vita")
set(XSPE_MACHINE_MAKER "Sony")
set(XSPE_MACHINE_KIND handheld)
set(XSPE_GUESTS arm usse gxm)
set(XSPE_ARM_MODES a32)
# the guest whose recompiler runs the CPU (cmake/switch.cmake): A32's, src/rec/a32<host>.lisp
set(XSPE_MACHINE_REC a32)
# onto PowerPC the interpreter is the default, and why (cmake/switch.cmake)
set(XSPE_MACHINE_REC_ON_REQUEST_ppc "it has not run on a PowerPC machine yet")
# the Vita's CPU model: the Cortex-A9's ARMv7-A, VFPv3-D32 and NEON (src/isa/a32/model/a9.lisp), unless the
# user's -DXSPE_A32_MODELS says otherwise
if(NOT DEFINED CACHE{XSPE_A32_MODELS})
    set(XSPE_A32_MODELS a9 CACHE STRING "AArch32 CPU models: src/isa/arm/a32/model/<model>.lisp, a list (cmake/models.cmake)")
endif()
xspe_isa_old_model(a32 XSPE_A32_MODEL)
set(XSPE_MACHINE_MODES hle lle)
# the main CPU's model, which a window's title names after the machine (cmake/switch.cmake): the Cortex-A9's model
list(GET XSPE_A32_MODELS 0 XSPE_MACHINE_CPU)
# the network state's sockets (src/lib/net.lisp): sceNet's IDs 1 to 32
set(XSPE_MACHINE_NET_SOCKETS 32)
set(XSPE_MACHINE_AREAS sys/vita/hle)
set(XSPE_MACHINE_HLE_AREAS sys/vita/hle)
# the binary only: the entry
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# the calling convention its programs are compiled to (src/core/abi.lisp: the HLE's arguments, the stack's facts)
set(XSPE_MACHINE_ABI aapcs32)
