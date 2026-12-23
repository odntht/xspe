# SPDX-License-Identifier: GPL-3.0-or-later
# TRS-80 MC-10 Micro Color Computer (src/sys/mc10/README.md): Motorola MC6803
# at 0.895 MHz (src/isa/m6800) with 128-byte internal RAM and 16-bit timer/OCF
# IRQ, MC6847 VDG 256x192 9-colour renderer, 1-bit sound DAC (BFFFh bit 7),
# 20 KiB RAM (4000h-8FFFh), 8x7 keyboard matrix, and MC10/ROM loader.
set(XSPE_MACHINE_NAME "TRS-80 MC-10")
set(XSPE_MACHINE_MAKER "Tandy")
set(XSPE_MACHINE_KIND computer)
set(XSPE_GUESTS m6800 mc6847)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU m6800)
set(XSPE_MACHINE_PIXELS mc6847:vdg)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
