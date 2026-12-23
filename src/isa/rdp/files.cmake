# SPDX-License-Identifier: GPL-3.0-or-later
# The N64's RDP as an ISA (src/isa/rdp/README.md): its commands, TMEM and
# the texture unit, the pixel pipeline and the rasteriser, drawing into
# RDRAM; a pixel's rules as instructions.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/tmem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp
    ${CMAKE_CURRENT_LIST_DIR}/raster.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cmd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/exec.lisp
    ${CMAKE_CURRENT_LIST_DIR}/geom.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rules.lisp)
