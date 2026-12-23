# SPDX-License-Identifier: GPL-3.0-or-later
# Load after XSPE_CORE and XSPE_LIB. The existing frontend keeps its own build.
block(PROPAGATE gui_catalog)
    include(${CMAKE_CURRENT_LIST_DIR}/catalog.cmake)
endblock()
include(${CMAKE_CURRENT_LIST_DIR}/machines.cmake)
set(gui_machines ${CMAKE_CURRENT_BINARY_DIR}/gui-machines.lisp)
xspe_gui_machines(${gui_machines} ${CMAKE_CURRENT_LIST_DIR}/../../..)
set(gui_options ${CMAKE_CURRENT_BINARY_DIR}/gui-options.lisp)
xspe_gui_options(${gui_options} ${CMAKE_CURRENT_LIST_DIR}/../../..)
set(XSPE_GUI
    ${CMAKE_CURRENT_LIST_DIR}/../ui/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/../ui/edit.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${gui_catalog}
    ${CMAKE_CURRENT_LIST_DIR}/browser.lisp
    ${CMAKE_CURRENT_LIST_DIR}/parts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/canvas.lisp
    ${CMAKE_CURRENT_LIST_DIR}/icons.lisp
    ${CMAKE_CURRENT_LIST_DIR}/letters.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ground.lisp
    ${CMAKE_CURRENT_LIST_DIR}/words.lisp
    ${CMAKE_CURRENT_LIST_DIR}/system.lisp
    ${gui_machines}
    ${gui_options}
    ${CMAKE_CURRENT_LIST_DIR}/rows.lisp
    ${CMAKE_CURRENT_LIST_DIR}/scan.lisp
    ${CMAKE_CURRENT_LIST_DIR}/kits.lisp
    ${CMAKE_CURRENT_LIST_DIR}/launch.lisp
    ${CMAKE_CURRENT_LIST_DIR}/making.lisp
    ${CMAKE_CURRENT_LIST_DIR}/running.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sources.lisp
    ${CMAKE_CURRENT_LIST_DIR}/lists.lisp
    ${CMAKE_CURRENT_LIST_DIR}/own.lisp
    ${CMAKE_CURRENT_LIST_DIR}/machine.lisp
    ${CMAKE_CURRENT_LIST_DIR}/look.lisp
    ${CMAKE_CURRENT_LIST_DIR}/splash.lisp
    ${CMAKE_CURRENT_LIST_DIR}/screen.lisp
    ${CMAKE_CURRENT_LIST_DIR}/main.lisp)
# xspe_gui_program(OUT [SYSTEM s] [WINDOW w] [PRESENTER p] [DIR d] [TARGET t]): what only the program has, before present.lisp: its
# commit and the mark, looked up at each build (program.cmake). Without the words it is the program of this build; a release
# (release.cmake) is for another system
function(xspe_gui_program out)
    cmake_parse_arguments(PARSE_ARGV 1 p "" "SYSTEM;WINDOW;PRESENTER;DIR;TARGET" "")
    find_program(XSPE_RSVG_CONVERT rsvg-convert)
    if(NOT XSPE_RSVG_CONVERT)
        message(STATUS "The Lisp menu has no mark at its start: rsvg-convert (librsvg) is not here to draw dist/mascot.svg")
    endif()
    # which of system.lisp's systems this is (a kit that is built on Windows has XSPE_PLATFORM=unix)
    if(NOT p_SYSTEM AND XSPE_ON_WINDOWS)
        set(p_SYSTEM windows)
    endif()
    foreach(v "SYSTEM|${XSPE_PLATFORM}" "WINDOW|${XSPE_WINDOW_HOST_IS}" "PRESENTER|${XSPE_GPU}" "DIR|${CMAKE_CURRENT_BINARY_DIR}"
            "TARGET|xspe_xmb_program")
        string(REPLACE "|" ";" v "${v}")
        list(POP_FRONT v name)
        if(NOT p_${name})
            set(p_${name} ${v})
        endif()
    endforeach()
    set(files ${p_DIR}/commit.lisp ${p_DIR}/mark.lisp)
    add_custom_target(${p_TARGET}
        COMMAND ${CMAKE_COMMAND} -DSRC=${PROJECT_SOURCE_DIR} -DGPU=${p_PRESENTER} -DPLATFORM=${p_SYSTEM} -DWINDOW=${p_WINDOW}
            "-DRSVG=$<$<BOOL:${XSPE_RSVG_CONVERT}>:${XSPE_RSVG_CONVERT}>" -DOUT=${p_DIR} -P ${PROJECT_SOURCE_DIR}/tools/gui/src/program.cmake
        BYPRODUCTS ${files} VERBATIM)
    set(${out} ${files} PARENT_SCOPE)
endfunction()
