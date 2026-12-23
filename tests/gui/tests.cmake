# SPDX-License-Identifier: GPL-3.0-or-later
include(${PROJECT_SOURCE_DIR}/tools/gui/src/files.cmake)
add_test(NAME gui_ctil0_sources
    COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -P ${CMAKE_CURRENT_LIST_DIR}/ctil0_sources.cmake)
# xspe's own builder (tools/gui: a menu's "Make it", xmb --build) reads the tree's CMake files as CMake does, and configures
# a kit
if(CMAKE_HOST_UNIX AND NOT CMAKE_CROSSCOMPILING)
    include(${PROJECT_SOURCE_DIR}/tools/gui/src/builder.cmake)
    xspe_gui_builder(gui_test_builder)
    foreach(s cmakeprop cmakepath regex relpath)
        add_test(NAME gui_builder_${s}
            COMMAND ${CMAKE_COMMAND} -DBUILDER=$<TARGET_FILE:gui_test_builder>
                -DSCRIPT=${PROJECT_SOURCE_DIR}/tools/gui/tests/${s}.cmake -P ${CMAKE_CURRENT_LIST_DIR}/builder.cmake)
    endforeach()
    add_test(NAME gui_builder_configures
        COMMAND ${CMAKE_COMMAND} -DBUILDER=$<TARGET_FILE:gui_test_builder> -DMACHINE=subleq -DSRC=${PROJECT_SOURCE_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gui-builder-kit -P ${CMAKE_CURRENT_LIST_DIR}/builder.cmake)
    # it fetches, checks and unpacks a published plan set as CMake does, and says the same (cmake/planset.cmake)
    add_test(NAME gui_builder_planset
        COMMAND ${CMAKE_COMMAND} -DBUILDER=$<TARGET_FILE:gui_test_builder> -DSRC=${PROJECT_SOURCE_DIR}
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gui-builder-planset -P ${PROJECT_SOURCE_DIR}/tests/isel/plansetauto.cmake)
endif()
# the menu with the C menu's tree of machines for its tests, which stays as it is when xspe gets another machine
xspe_gui_machines(${CMAKE_CURRENT_BINARY_DIR}/gui-machines-test.lisp ${PROJECT_SOURCE_DIR}/tools/gui/tests/tree)
xspe_gui_options(${CMAKE_CURRENT_BINARY_DIR}/gui-options-test.lisp ${PROJECT_SOURCE_DIR}/tools/gui/tests/tree)
string(REPLACE "/gui-machines.lisp" "/gui-machines-test.lisp" gui_test_tree "${XSPE_GUI}")
string(REPLACE "/gui-options.lisp" "/gui-options-test.lisp" gui_test_tree "${gui_test_tree}")
# the options' generator on the description that the C menu's reader is tested with (tools/gui/tests/mopts.sh), by its text
set(gui_t1 ${PROJECT_SOURCE_DIR}/tools/gui/tests/mopts/src/sys/t1/main.lisp)
file(CONFIGURE OUTPUT ${CMAKE_CURRENT_BINARY_DIR}/gui-options-t1.lisp.txt @ONLY CONTENT "mode hle hle
mode hle services
mode mle mle
mode mle services
mode lle lle
mode lle devices
machine t1
file @gui_t1@
")
xspe_gui_optiongen(${CMAKE_CURRENT_BINARY_DIR}/gui-options-t1.lisp ${gui_t1})
add_custom_target(gui_test_options ALL
    DEPENDS ${CMAKE_CURRENT_BINARY_DIR}/gui-options-test.lisp ${CMAKE_CURRENT_BINARY_DIR}/gui-options-t1.lisp)
add_test(NAME gui_options_same
    COMMAND ${CMAKE_COMMAND} -DGOT=${CMAKE_CURRENT_BINARY_DIR}/gui-options-t1.lisp
        -DWANT=${PROJECT_SOURCE_DIR}/tools/gui/tests/mopts.txt -P ${CMAKE_CURRENT_LIST_DIR}/options.cmake)
set(gui_choice_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/choice.lisp)
xspe_eval_test(gui_choice ${gui_choice_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_choice ${gui_choice_in})
# the lists by the C menu's own text cases (panels.cmake), and on every system
set(gui_panels_in ${XSPE_CORE} ${XSPE_LIB} ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/cases.lisp ${CMAKE_CURRENT_LIST_DIR}/panels.lisp)
xspe_eval_test(gui_panels ${gui_panels_in} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_test(gui_panels ${gui_panels_in})
add_test(NAME gui_panels_same
    COMMAND ${CMAKE_COMMAND} -DGOT=${PROJECT_SOURCE_DIR}/tests/golden/gui_panels.out
        -DWANT=${PROJECT_SOURCE_DIR}/tools/gui/tests/xmb.txt
        "-DSKIP=^..(off|item) (Update xspe sources|Download xspe sources|Sources branch)" -P ${CMAKE_CURRENT_LIST_DIR}/panels.cmake)
# emulators made from the menu by a builder that is a shell script. Lowered alone: the reference has no children
if(NOT WIN32)
    xspe_lower_run(lower_gui_making gui_making ${XSPE_CORE} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/run/package.lisp
        ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/making.lisp NO_ECL)
    # the sources' update and the branches, by a builder that is a shell script
    xspe_lower_run(lower_gui_sources gui_sources ${XSPE_CORE} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/run/package.lisp
        ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/cases.lisp
        ${CMAKE_CURRENT_LIST_DIR}/sources.lisp NO_ECL)
    # the C menu's cases in which an emulator runs, beside the menu
    xspe_lower_run(lower_gui_runs gui_runs ${XSPE_CORE} ${XSPE_LIB} ${PROJECT_SOURCE_DIR}/src/run/package.lisp
        ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${gui_test_tree} ${CMAKE_CURRENT_LIST_DIR}/cases.lisp
        ${CMAKE_CURRENT_LIST_DIR}/runs.lisp NO_ECL)
endif()
# they use the folder WORK, whose name is in the C menu's texts
foreach(t lower_gui_panels lower_gui_panels_be lower_gui_panels_ecl gui_panels_ecl lower_gui_runs lower_gui_runs_be lower_gui_sources
        lower_gui_sources_be)
    if(TEST ${t})
        set_tests_properties(${t} PROPERTIES RESOURCE_LOCK gui_work_folder)
    endif()
endforeach()
# a home of the test's own: the menu that starts with no words has its settings there (runs.lisp)
foreach(t lower_gui_runs lower_gui_runs_be)
    if(TEST ${t})
        set_tests_properties(${t} PROPERTIES ENVIRONMENT "HOME=${CMAKE_CURRENT_BINARY_DIR}/gui-home;XDG_CONFIG_HOME=")
    endif()
endforeach()
add_test(NAME gui_runs_same
    COMMAND ${CMAKE_COMMAND} -DGOT=${PROJECT_SOURCE_DIR}/tests/golden/lower_gui_runs.out
        -DWANT=${PROJECT_SOURCE_DIR}/tools/gui/tests/xmb.txt -P ${CMAKE_CURRENT_LIST_DIR}/panels.cmake)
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
