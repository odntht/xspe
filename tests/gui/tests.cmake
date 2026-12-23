# SPDX-License-Identifier: GPL-3.0-or-later
include(${PROJECT_SOURCE_DIR}/tools/gui/src/files.cmake)
add_test(NAME gui_ctil0_sources
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -P ${CMAKE_CURRENT_LIST_DIR}/ctil0_sources.cmake)
# the menu with the C menu's tree of machines for its tests, which stays as it is when xspe gets another machine
xspe_gui_machines(${CMAKE_CURRENT_BINARY_DIR}/gui-machines-test.lisp ${PROJECT_SOURCE_DIR}/tools/gui/tests/tree)
string(REPLACE "/gui-machines.lisp" "/gui-machines-test.lisp" gui_test_tree "${XSPE_GUI}")
set(gui_choice_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/choice.lisp)
xspe_eval_test(gui_choice ${gui_choice_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_choice ${gui_choice_in})
# the lists by the C menu's own text cases (panels.cmake), and on every system
set(gui_panels_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/panels.lisp)
xspe_eval_test(gui_panels ${gui_panels_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_panels ${gui_panels_in})
add_test(NAME gui_panels_same
    COMMAND ${CMAKE_COMMAND} -DGOT=${PROJECT_SOURCE_DIR}/tests/golden/gui_panels.out
        -DWANT=${PROJECT_SOURCE_DIR}/tools/gui/tests/xmb.txt
        "-DSKIP=^..(off|item) (Update xspe sources|Sources branch)" -P ${CMAKE_CURRENT_LIST_DIR}/panels.cmake)
set(gui_frames_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/frames.lisp)
xspe_eval_test(gui_frames ${gui_frames_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_frames ${gui_frames_in})
set(gui_kit_touch_in ${XSPE_CORE} ${XSPE_LIB} ${CMAKE_CURRENT_LIST_DIR}/kit_touch.lisp)
xspe_eval_test(gui_kit_touch ${gui_kit_touch_in} ${PROJECT_SOURCE_DIR}/tests/window/run.lisp)
xspe_lower_test(gui_kit_touch ${gui_kit_touch_in})
set(gui_touch_launch_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/touch_launch.lisp)
xspe_eval_test(gui_touch_launch ${gui_touch_launch_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_touch_launch ${gui_touch_launch_in})
set(gui_xmb_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/xmb.lisp)
xspe_eval_test(gui_xmb ${gui_xmb_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_xmb ${gui_xmb_in})
