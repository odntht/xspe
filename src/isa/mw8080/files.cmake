# SPDX-License-Identifier: GPL-3.0-or-later
# The picture of Midway's 8080 boards (src/isa/mw8080/README.md): a pixel as instructions.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp)
