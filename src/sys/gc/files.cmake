# SPDX-License-Identifier: GPL-3.0-or-later
# The GameCube's hardware around its CPU (src/isa/ppc, the Gekko): the clock and interrupts,
# the video, serial and expansion interfaces, the DSP's interface and ARAM, the audio and disc
# interfaces, the graphics processor's registers, the memory map, the DOL boot, the picture and
# the run loop (src/sys/gc/README.md). Each file is loaded after those it calls.
# the model (model.lisp: the GameCube), or the one of the machine built on this area (its XSPE_GC_MODEL)
if(NOT XSPE_GC_MODEL)
    set(XSPE_GC_MODEL ${CMAKE_CURRENT_LIST_DIR}/model.lisp)
endif()
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${XSPE_GC_MODEL}
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/exi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/si.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dsp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ai.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rvz.lisp
    ${CMAKE_CURRENT_LIST_DIR}/di.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bus.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dol.lisp
    ${CMAKE_CURRENT_LIST_DIR}/present.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp)
