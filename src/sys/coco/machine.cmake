# SPDX-License-Identifier: GPL-3.0-or-later
# TRS-80 Color Computer (CoCo 2) home computer (src/sys/coco/README.md):
# Motorola MC6809E at 0.895 MHz (src/isa/m6809), dual Motorola MC6821 PIAs
# (src/dev/io/m6821, FF00h/FF20h: FS VSync IRQ & 6-bit audio DAC), MC6883 SAM
# (FFC0h-FFDFh), MC6847 VDG 256x192 colour renderer (SG4/CG2/CG3/CG6/RG6),
# 64 KiB RAM, and CoCo .BIN / cartridge ROM loader.
set(XSPE_MACHINE_NAME "TRS-80 Color Computer")
set(XSPE_MACHINE_MAKER "Tandy")
set(XSPE_MACHINE_KIND computer)
set(XSPE_GUESTS m6809 mc6847)
set(XSPE_MACHINE_BASE dev/io/m6821)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU m6809)
set(XSPE_MACHINE_PIXELS mc6847:vdg)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
