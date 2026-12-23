# SPDX-License-Identifier: GPL-3.0-or-later
# The Wii's Starlet (ARM926EJ-S) low-level emulation area (XSPE_MODE=lle, XSPE_DEVICES=ON).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mmu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/starlet.lisp
    ${CMAKE_CURRENT_LIST_DIR}/wlan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/btusb.lisp
    ${CMAKE_CURRENT_LIST_DIR}/usb.lisp
    ${CMAKE_CURRENT_LIST_DIR}/run.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sffs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nand.lisp)
