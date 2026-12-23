# SPDX-License-Identifier: GPL-3.0-or-later
# The PS1's GPU as an ISA (src/isa/psxgpu/README.md): GP0 and GP1 commands,
# their semantics on the abstract graphics state and VRAM, and the rules of
# what they draw.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prim.lisp
    ${CMAKE_CURRENT_LIST_DIR}/draw.lisp
    ${CMAKE_CURRENT_LIST_DIR}/defgpu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/raster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gp0.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gp1.lisp)
