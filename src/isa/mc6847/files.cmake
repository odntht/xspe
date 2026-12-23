# SPDX-License-Identifier: GPL-3.0-or-later
# Motorola's MC6847 video display generator (src/isa/mc6847/README.md): a pixel of its picture as instructions.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp)
