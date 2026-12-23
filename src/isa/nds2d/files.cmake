# SPDX-License-Identifier: GPL-3.0-or-later
# The DS's two 2D engines (src/isa/nds2d/README.md): backgrounds, objects,
# windows, colour effects, mosaic, the display modes, the master
# brightness and engine A's display capture, a line at a time.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/obj.lisp
    ${CMAKE_CURRENT_LIST_DIR}/line.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cap.lisp)
# the rules of a pixel (pixel.lisp): no machine draws by them yet, so the tests alone load them
set(XSPE_NDS2D_PIXEL ${CMAKE_CURRENT_LIST_DIR}/pixel.lisp)
