# SPDX-License-Identifier: GPL-3.0-or-later
# ColecoVision console (src/sys/coleco/README.md): Zilog Z80 at 3.579545 MHz
# (src/isa/z80), Texas Instruments TMS9918A VDP (src/dev/video/tms9918, ports A0h-BFh,
# VBlank wired to Z80 NMI), Texas Instruments SN76489 PSG (src/dev/audio/sn76489,
# ports E0h-FFh), 1 KiB Work RAM mirrored across 6000h-7FFFh, dual-mode
# joystick/keypad controllers, optional 8 KiB BIOS ROM, and 32 KiB cartridge loader.
set(XSPE_MACHINE_NAME "ColecoVision")
set(XSPE_MACHINE_MAKER "Coleco")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS z80 tms9918a)
set(XSPE_MACHINE_REC z80)
set(XSPE_MACHINE_BASE dev/video/tms9918 dev/audio/sn76489)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU z80)
set(XSPE_MACHINE_PIXELS tms9918a:vdp)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
