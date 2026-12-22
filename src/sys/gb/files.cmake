# SPDX-License-Identifier: GPL-3.0-or-later
# The Game Boy's hardware around its GBSM83 (src/sys/gb/README.md): the clock, the memory's places and the
# interrupts (sched.lisp), the cartridge and its controllers (cart.lisp), the timer, the buttons, the serial port,
# the OAM DMA, the PPU, the APU, the memory map, the picture, the start (boot.lisp), the GBSM83's bus (bus.lisp) and
# the run loop. Each file's globals are defined before a later file reads them.
# the model (model.lisp: the Game Boy), or the one of the machine built on this area (its XSPE_GB_MODEL)
if(NOT XSPE_GB_MODEL)
    set(XSPE_GB_MODEL ${CMAKE_CURRENT_LIST_DIR}/model.lisp)
endif()
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../../lib/savefile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${XSPE_GB_MODEL}
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cart.lisp
    ${CMAKE_CURRENT_LIST_DIR}/timer.lisp
    ${CMAKE_CURRENT_LIST_DIR}/joypad.lisp
    ${CMAKE_CURRENT_LIST_DIR}/serial.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dma.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ppu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/apu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/boot.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bus.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp)
