# SPDX-License-Identifier: GPL-3.0-or-later
# A program for a card of this machine: INPUT emitted against the platform and the resolutes RES (a list of their
# names), compiled and run. It prints "NAME: PASS", or "SKIP: " and why.
# cmake -DCTIL=... -DCC=... -DRT=<resolute dir> -DNAME=... "-DRES=..." "-DINPUT=..." -DOUT=<dir> [-DPREFIX=...] -P hw.cmake
cmake_minimum_required(VERSION 3.28)
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../../caches.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../../prefix.cmake)
file(MAKE_DIRECTORY ${OUT})
set(names ${host_res})
set(sources)
set(folders)
foreach(r ${RES})
    string(APPEND names ",${r}")
    list(APPEND sources ${RT}/${r}/${r}.c)
    list(APPEND folders -I${RT}/${r})
endforeach()
execute_process(COMMAND ${CTIL} --emit ${OUT}/${NAME}.c ${ctil_cache_args} ${ctil_prefix} -R ${names} ${INPUT}
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit failed (${rc}): ${err}${out}")
endif()
xspe_cc_build(${OUT}/${NAME}${host_exe}
    FLAGS -std=c99 -O2 -Wall -Wextra -Werror ${cc_prefix} ${host_inc} ${folders}
        -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function
        -Wno-unused-but-set-variable
    SOURCES ${sources} ${host_src} ${OUT}/${NAME}.c
    LINK ${host_libs})
execute_process(COMMAND ${OUT}/${NAME}${host_exe} OUTPUT_VARIABLE run_out ERROR_VARIABLE run_err RESULT_VARIABLE rc)
message(STATUS "${run_out}${run_err}")
if(NOT rc EQUAL 0 OR "${run_out}" MATCHES "${NAME}: FAIL")
    message(FATAL_ERROR "${NAME} failed (${rc}):\n${run_out}${run_err}")
endif()
if(NOT "${run_out}" MATCHES "SKIP: " AND NOT "${run_out}" MATCHES "${NAME}: PASS")
    message(FATAL_ERROR "${NAME} did not report PASS or SKIP:\n${run_out}${run_err}")
endif()
