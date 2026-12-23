# SPDX-License-Identifier: GPL-3.0-or-later
# N-Gage (src/sys/ngage/README.md): ARM920T / ARMv4T at 104 MHz (src/isa/a32, model arm7tdmi with
# XSPE_A32_BUS), 16 MiB SDRAM, 176x208 LCD framebuffer (RGB444/RGB565/XRGB8888), keypad & audio
# MMIO, Symbian OS 6.1 (EKA1) executive SWI HLE, and Symbian E32 / ARM ELF32 / raw binary loader.
# the machine's short name, its maker and its kind, for the front ends (docs/machines.md, "The names")
set(XSPE_MACHINE_NAME "Nokia N-Gage")
set(XSPE_MACHINE_MAKER "Nokia")
set(XSPE_MACHINE_KIND handheld)
set(XSPE_GUESTS arm scanout)
set(XSPE_ARM_MODES a32)
xspe_machine_models(a32 arm7tdmi REQUIRE arm7tdmi)
set(XSPE_A32_BUS ON)
set(XSPE_MACHINE_BASE dev/video/fbpicture)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU arm7tdmi)
set(XSPE_MACHINE_PIXELS scanout:scan)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI aapcs32)
