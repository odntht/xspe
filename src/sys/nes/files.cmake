# SPDX-License-Identifier: GPL-3.0-or-later
# The NES's hardware around its 2A03 (src/sys/nes/README.md): the clocks (sched.lisp), the cartridge (cart.lisp)
# and its mapper (mapper.lisp),
# the picture's colours and a frame's end (present.lisp), the 2C02 PPU (ppu.lisp), the APU (apu.lisp), the
# controllers (pad.lisp), the memory map and the bus's cycles (mem.lisp), power on and reset (boot.lisp) and the
# run loop (loop.lisp). Each file is loaded after those it calls.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../../lib/savefile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cart.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mapper.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ppu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/render.lisp
    ${CMAKE_CURRENT_LIST_DIR}/apu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pad.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/boot.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp)
