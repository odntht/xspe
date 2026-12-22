# SPDX-License-Identifier: GPL-3.0-or-later
# Sega Master System 8-bit home console (src/sys/sms/README.md): Zilog Z80 at
# 3.579545 MHz (src/isa/z80), Sega 315-5124 VDP Mode 4 (256x192 64-colour CRAM,
# scrolling 4-bpp tilemap, 64 sprites, VBlank & Line IRQs) with its PSG
# (src/dev/audio/sn76489, model segapsg), Sega 3-slot ROM/SRAM mapper, 8 KiB RAM, .sms ROM loader.
set(XSPE_MACHINE_NAME "Master System")
set(XSPE_MACHINE_MAKER "Sega")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS z80)
set(XSPE_MACHINE_REC z80)
set(XSPE_MACHINE_BASE dev/audio/sn76489)
set(XSPE_SN76489_MODEL segapsg)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU z80)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
