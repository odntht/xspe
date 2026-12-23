# SPDX-License-Identifier: GPL-3.0-or-later
# xspe's own builder (tools/gui, the program xmbtools), which reads the tree's CMake files with no CMake: with SCRIPT, what a
# script prints there is what this CMake prints; with MACHINE, it configures a kit of that machine to its end. A command
# that the tree's files begin to use and the builder does not know stops it, and then no menu can make an emulator.
# cmake -DBUILDER=<xmbtools> [-DSCRIPT=<file>] [-DMACHINE=<name> -DSRC=<tree> -DOUT=<dir>] -P builder.cmake
cmake_minimum_required(VERSION 3.28)
if(SCRIPT)
    execute_process(COMMAND ${CMAKE_COMMAND} -P ${SCRIPT} RESULT_VARIABLE want_rc OUTPUT_VARIABLE want ERROR_VARIABLE want)
    execute_process(COMMAND ${BUILDER} -P ${SCRIPT} RESULT_VARIABLE got_rc OUTPUT_VARIABLE got ERROR_VARIABLE got)
    if(NOT want_rc EQUAL 0 OR NOT got_rc EQUAL 0 OR want STREQUAL "" OR NOT got STREQUAL want)
        message(FATAL_ERROR "${SCRIPT}:\n--- CMake (${want_rc})\n${want}--- the builder (${got_rc})\n${got}")
    endif()
endif()
if(MACHINE)
    file(REMOVE_RECURSE ${OUT})
    execute_process(COMMAND ${BUILDER} --build ${MACHINE} --configure-only --src ${SRC} --out ${OUT}
        RESULT_VARIABLE rc OUTPUT_VARIABLE text ERROR_VARIABLE text)
    if(NOT rc EQUAL 0)
        string(LENGTH "${text}" n)
        if(n GREATER 3000)
            math(EXPR n "${n} - 3000")
            string(SUBSTRING "${text}" ${n} -1 text)
        endif()
        message(FATAL_ERROR "xmbtools --build ${MACHINE} --configure-only: ${rc}\n${text}")
    endif()
endif()
