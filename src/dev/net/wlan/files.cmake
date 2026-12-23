# SPDX-License-Identifier: GPL-3.0-or-later
# A Broadcom BCM4318 wireless card (bcm4318.lisp): the chip's cores behind the one IO function of an SD card
# (src/dev/storage/sdcard/sdio.lisp).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bcm4318.lisp)
