# SPDX-License-Identifier: GPL-3.0-or-later
# What an emulator binary needs around a machine: the command line, settings
# for the platform, pacing to real time, the machine interface (the shared
# options, run loop, control mode, save states). The machine's own part
# (its XSPE_MACHINE_MAIN, src/sys/<machine>/machine.cmake) loads after it.
list(APPEND XSPE_LISP
    ${XSPE_HOST_WORDS_LISP}
    ${XSPE_GEN_DIR}/planset.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cli.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pace.lisp
    ${CMAKE_CURRENT_LIST_DIR}/machine.lisp)
