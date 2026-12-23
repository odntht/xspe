# SPDX-License-Identifier: GPL-3.0-or-later
# Texas Instruments' TMS9918A video display processor (src/isa/tms9918a/README.md): a pixel of its picture as instructions.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp)
