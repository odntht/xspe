# SPDX-License-Identifier: GPL-3.0-or-later
# Shared USB host controller core (src/dev/usb/core/README.md):
# usb-hc base struct, DMA memory window, visit guard, port decoder, periodic stepping,
# and standard USB protocol/SETUP helpers (dev.usb.core). Idempotent across controllers.
set(_xspe_dev_usb_core_files
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/core.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hidkbd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/usbdev.lisp)
foreach(_f IN LISTS _xspe_dev_usb_core_files)
    if(NOT "${_f}" IN_LIST XSPE_LISP)
        list(APPEND XSPE_LISP "${_f}")
    endif()
endforeach()
