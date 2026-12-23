# SPDX-License-Identifier: GPL-3.0-or-later
# SG-1000 / SC-3000 8-bit home system (src/sys/sg1000/README.md): Zilog Z80 at
# 3.579545 MHz (src/isa/z80), Texas Instruments TMS9918A VDP (src/dev/video/tms9918,
# ports BEh/BFh, VBlank IRQ), Texas Instruments SN76489 PSG (src/dev/audio/sn76489,
# ports 40h-7Fh), Intel 8255A PPI (src/dev/io/i8255, ports DCh-DFh, dual joystick
# & keyboard matrix), 1 KiB mirrored Work RAM, and up to 48 KiB cartridge loader.
set(XSPE_MACHINE_NAME "SG-1000")
set(XSPE_MACHINE_MAKER "Sega")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS z80 tms9918a)
set(XSPE_MACHINE_REC z80)
set(XSPE_MACHINE_BASE dev/video/tms9918 dev/audio/sn76489 dev/io/i8255)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU z80)
set(XSPE_MACHINE_PIXELS tms9918a:vdp)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
