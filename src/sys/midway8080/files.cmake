# SPDX-License-Identifier: GPL-3.0-or-later
# Midway 8080 B&W arcade board hardware (src/sys/midway8080/README.md):
# 1.9968 MHz clocks & memory layout (sched.lisp), discrete sound trigger 48 kHz
# synthesizer (audio.lisp), 16-bit barrel shifter, memory/VRAM map & I/O ports
# (mem.lisp), the 1-bpp picture kept at VBlank (video.lisp; its pixel is src/isa/mw8080),
# ROM image loader (loader.lisp), picture hashing (present.lisp), and dual raster
# IM 0 interrupt (RST 1 / RST 2) run loop (loop.lisp).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/audio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/video.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loader.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp)
