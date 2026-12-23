# SPDX-License-Identifier: GPL-3.0-or-later
# The channels of an IBM System/370 (src/dev/bus/css/README.md): the CAW, CCWs, the CSW and the
# I/O interruptions, between the CPU's I/O instructions and the devices.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/css.lisp)
