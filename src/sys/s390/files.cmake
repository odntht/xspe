# SPDX-License-Identifier: GPL-3.0-or-later
# The System/370 around its CPU (src/sys/s390/README.md): the package, the CPU and its storage
# (cpu.lisp), the unit-record devices (ur.lisp), the channels' hooks and the DASDs (chan.lisp),
# the Hercules configuration (conf.lisp), the IPL and the run (loop.lisp).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cpu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ur.lisp
    ${CMAKE_CURRENT_LIST_DIR}/chan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/conf.lisp
    ${CMAKE_CURRENT_LIST_DIR}/loop.lisp)
