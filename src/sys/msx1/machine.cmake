# SPDX-License-Identifier: GPL-3.0-or-later
# MSX1 home computer (src/sys/msx1/README.md): Zilog Z80 at 3.579545 MHz
# (src/isa/z80), Texas Instruments TMS9918A VDP (src/dev/video/tms9918, ports 98h/99h,
# VBlank IRQ), General Instrument AY-3-8910 PSG (src/dev/audio/ay8910, ports A0h-A2h,
# audio + joystick ports), Intel 8255A PPI (src/dev/io/i8255, ports A8h-ABh,
# 4x16 KiB primary slot banking + keyboard matrix + key-click), 64 KiB RAM,
# optional 32 KiB BIOS ROM, and AB-header cartridge ROM loader.
set(XSPE_MACHINE_NAME "MSX1")
set(XSPE_MACHINE_MAKER "MSX")
set(XSPE_MACHINE_KIND computer)
set(XSPE_GUESTS z80 tms9918a)
set(XSPE_MACHINE_REC z80)
set(XSPE_MACHINE_BASE dev/video/tms9918 dev/audio/ay8910 dev/io/i8255)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU z80)
set(XSPE_MACHINE_PIXELS tms9918a:vdp)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
