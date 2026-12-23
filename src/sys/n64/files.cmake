# SPDX-License-Identifier: GPL-3.0-or-later
# The N64's hardware around its CPU, RSP and RDP: the clock and
# interrupts, RDRAM, the cartridge and its saves, the RCP's interfaces, the
# PIF, the memory map, the boot, the picture, the run loop
# (src/sys/n64/README.md). Each file is loaded after those it calls. The
# thread machinery (src/core/sched) comes first: the RSP runs as one of its
# units on a host thread (rspthr.lisp).
include(${CMAKE_CURRENT_LIST_DIR}/../../core/sched/files.cmake)
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../../lib/savefile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${XSPE_CORE_DEVREG}
    ${XSPE_CORE_WAITTURN}
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rspthr.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rdram.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cart.lisp
    ${CMAKE_CURRENT_LIST_DIR}/interfaces.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bus.lisp
    ${CMAKE_CURRENT_LIST_DIR}/save.lisp
    ${CMAKE_CURRENT_LIST_DIR}/libultra.lisp
    ${CMAKE_CURRENT_LIST_DIR}/waits.lisp
    ${CMAKE_CURRENT_LIST_DIR}/boot.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp)
# Host-neutral RDP -> core:grv 3D presenter adapter: loaded in XSPE_MACHINE_MAIN before show.lisp/main.lisp
# so it runs after present/isel on every GPU host without pulling presenter symbols into hardware-only tests.
if(XSPE_RDP_GRV)
    list(INSERT XSPE_MACHINE_MAIN 0 ${CMAKE_CURRENT_LIST_DIR}/rdpgrv.lisp)
endif()
# the RDP's pixels in lines, by the loops that the kit's build writes (machine.cmake, XSPE_MACHINE_LOOPS)
list(INSERT XSPE_MACHINE_MAIN 0 ${CMAKE_CURRENT_LIST_DIR}/../../isa/rdp/line.lisp ${CMAKE_CURRENT_LIST_DIR}/rdplines.lisp)
