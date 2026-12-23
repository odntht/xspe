# SPDX-License-Identifier: GPL-3.0-or-later
# The PS2's Graphics Synthesizer (src/isa/gs/README.md): its registers as an
# ISA, local memory and its layouts, the reference rasterizer, transfers,
# GIF packets, the privileged registers and the picture, and the pixel's
# and the triangle's rules as instructions.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/lmem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/regs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/draw.lisp
    ${CMAKE_CURRENT_LIST_DIR}/xfer.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gif.lisp
    ${CMAKE_CURRENT_LIST_DIR}/priv.lisp
    ${CMAKE_CURRENT_LIST_DIR}/page.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prim.lisp)
