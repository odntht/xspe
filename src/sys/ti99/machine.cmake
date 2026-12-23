# SPDX-License-Identifier: GPL-3.0-or-later
# Texas Instruments TI-99/4A home computer (src/sys/ti99/README.md):
# TI TMS9900 16-bit CPU at 3.0 MHz (src/isa/tms9900), TMS9918A VDP 256x192
# (src/dev/video/tms9918), TMS9919/SN76489 PSG (src/dev/audio/sn76489), TMS5220 LPC-10
# Speech Synthesizer (src/dev/audio/tms5220), 256 B scratchpad + 32 KiB expansion RAM,
# TMS9901 CRU keyboard/IRQ I/O, and flat / TI99 bundle ROM loader.
set(XSPE_MACHINE_NAME "TI-99/4A")
set(XSPE_MACHINE_MAKER "Texas Instruments")
set(XSPE_MACHINE_KIND home)
set(XSPE_GUESTS tms9900 tms9918a)
set(XSPE_MACHINE_BASE dev/video/tms9918 dev/audio/sn76489 dev/audio/tms5220)
set(XSPE_MACHINE_MODES hle)
set(XSPE_MACHINE_CPU tms9900)
set(XSPE_MACHINE_PIXELS tms9918a:vdp)
set(XSPE_MACHINE_GPUS vk sw)
set(XSPE_MACHINE_MAIN ${CMAKE_CURRENT_LIST_DIR}/show.lisp ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
set(XSPE_MACHINE_ABI none)
