# SPDX-License-Identifier: GPL-3.0-or-later
# Load after XSPE_CORE and XSPE_LIB. The existing frontend keeps its own build.
block(PROPAGATE gui_catalog)
    include(${CMAKE_CURRENT_LIST_DIR}/catalog.cmake)
endblock()
set(XSPE_GUI
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${gui_catalog}
    ${CMAKE_CURRENT_LIST_DIR}/browser.lisp
    ${CMAKE_CURRENT_LIST_DIR}/scan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/launch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/canvas.lisp
    ${CMAKE_CURRENT_LIST_DIR}/icons.lisp
    ${CMAKE_CURRENT_LIST_DIR}/letters.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ground.lisp
    ${CMAKE_CURRENT_LIST_DIR}/look.lisp
    ${CMAKE_CURRENT_LIST_DIR}/screen.lisp
    ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
