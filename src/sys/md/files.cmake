# SPDX-License-Identifier: GPL-3.0-or-later
# The Mega Drive's hardware around its 68000 (src/sys/md/README.md): the clocks and the memories' places
# (sched.lisp), the cartridge (cart.lisp), the picture (present.lisp), the VDP (vdp.lisp) and its lines' picture
# (render.lisp), the I/O chip and the pads (io.lisp), the YM2612's timers (ym.lisp), the memory map and the bus's
# cycles (mem.lisp), power on (boot.lisp) and the run loop (loop.lisp). Each file's globals are defined before a
# later file reads them.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../../lib/savefile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cart.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vdp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/render.lisp
    ${CMAKE_CURRENT_LIST_DIR}/io.lisp
    ${CMAKE_CURRENT_LIST_DIR}/psg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ym.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/z80bus.lisp
    ${CMAKE_CURRENT_LIST_DIR}/boot.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp)
