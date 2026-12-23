# SPDX-License-Identifier: GPL-3.0-or-later
# Midway 8080 B&W arcade board (src/sys/midway8080/README.md): Z80 executing the
# 8080 subset in IM 0 at 1.9968 MHz (src/isa/z80), 8 KiB Program ROM, 1 KiB Work
# RAM, 7 KiB 1-bpp Video RAM rotated 90 deg CCW to 224x256 portrait output,
# dedicated 16-bit hardware barrel shifter (ports 2/3/4), dual raster IM 0
# interrupts (RST 1 at line 96, RST 2 at line 224), discrete sound trigger ports
# (ports 3/5) with 48 kHz audio output, coin/player/DIP inputs and watchdog (port 6).
set(XSPE_MACHINE_NAME "Midway 8080")
set(XSPE_MACHINE_MAKER "Midway")
set(XSPE_MACHINE_KIND arcade)
set(XSPE_GUESTS z80 mw8080)
set(XSPE_MACHINE_REC z80)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU z80)
set(XSPE_MACHINE_PIXELS mw8080:screen)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
