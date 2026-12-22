# SPDX-License-Identifier: GPL-3.0-or-later
# cbcaot_a64 writes a load and a store as AArch64's own: a64native.c (-DXCC, -DCBCAOT_A64, -DPYTHON, -DSRC, -DOUT), once
# with its accesses and once with -DORDER its acquires, releases and atomic changes, to an object whose calls of the
# interpreter's step and whose barriers a64native.py counts. An access with no plan is no error of cbcaot's: its block
# calls the step, and a standalone program, which has no interpreter, ends there
cmake_minimum_required(VERSION 3.28)

file(MAKE_DIRECTORY "${OUT}")
foreach(what memory order)
    set(def)
    if(what STREQUAL "order")
        set(def -DORDER)
    endif()
    execute_process(COMMAND "${XCC}" -t aarch64-aapcs -O2 ${def} --native --exe "${OUT}/${what}.cbc" "${SRC}/tests/xcc/a64native.c"
        RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "xcc on a64native.c (${what}) ended with ${rc}:\n${out}${err}")
    endif()
    execute_process(COMMAND "${CBCAOT_A64}" "${OUT}/${what}.cbc" OUTPUT_FILE "${OUT}/${what}.o" RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "cbcaot_a64 (${what}) ended with ${rc}:\n${err}")
    endif()
    execute_process(COMMAND "${PYTHON}" "${SRC}/tests/xcc/a64native.py" ${what} "${OUT}/${what}.o" RESULT_VARIABLE rc
        OUTPUT_VARIABLE out ERROR_VARIABLE err)
    message(STATUS "${out}")
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${err}")
    endif()
endforeach()
