# SPDX-License-Identifier: GPL-3.0-or-later
# A frame buffer in memory as a display controller scans it out (src/isa/scanout/README.md): a pixel as instructions.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp)
