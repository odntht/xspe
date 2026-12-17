# SPDX-License-Identifier: GPL-3.0-or-later
# Self-checking lowered C test runner (emits C with ctil, compiles with resolute, runs, checks exit 0 & PASS).
cmake_minimum_required(VERSION 3.28)
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../prefix.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../caches.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../../cmake/rsp.cmake)
file(MAKE_DIRECTORY ${OUT})
set(rsp "${OUT}/${NAME}.rsp")
set(cfile "${OUT}/${NAME}.c")
xspe_write_rsp("${rsp}" ${INPUT})
execute_process(COMMAND ${CTIL} --emit "${cfile}" ${ctil_cache_args} ${ctil_prefix} "@${rsp}"
    OUTPUT_VARIABLE emit_out ERROR_VARIABLE emit_err RESULT_VARIABLE emit_rc)
file(REMOVE "${rsp}")
if(NOT emit_rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit failed (${emit_rc}): ${emit_err}${emit_out}")
endif()
set(exe "${OUT}/${NAME}${host_exe}")
execute_process(COMMAND ${CC} -std=c99 -ffp-contract=off -O2 -Wall -Wextra -Werror
        -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function -Wno-unused-but-set-variable
        ${cc_prefix} ${host_inc} "${cfile}" ${host_src} ${host_libs} -o "${exe}"
    OUTPUT_VARIABLE cc_out ERROR_VARIABLE cc_err RESULT_VARIABLE cc_rc)
if(NOT cc_rc EQUAL 0)
    message(FATAL_ERROR "compiling ${cfile} failed (${cc_rc}): ${cc_err}${cc_out}")
endif()
execute_process(COMMAND "${exe}" OUTPUT_VARIABLE run_out ERROR_VARIABLE run_err RESULT_VARIABLE run_rc)
if(NOT run_rc EQUAL 0 OR NOT run_out MATCHES "(^|\n)PASS(\r?\n|$)")
    message(FATAL_ERROR "${NAME} failed (${run_rc}): stdout=${run_out} stderr=${run_err}")
endif()
