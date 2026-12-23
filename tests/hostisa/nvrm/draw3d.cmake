# SPDX-License-Identifier: GPL-3.0-or-later
# Emits a test over tests/hostisa/nvrm/draw3d.lisp against platform + nvrm resolutes and runs it live on an NVIDIA card.
# cmake -DCTIL=... -DCC=... -DRT=<resolute dir> -DNAME=... "-DINPUT=..." -DOUT=<dir> [-DPREFIX=...] [-DSCREEN=1] -P draw3d.cmake
# SCREEN: with the screen's host, for a test that draws by the software presenter too (offscreen)
cmake_minimum_required(VERSION 3.28)
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../../caches.cmake)
include(${CMAKE_CURRENT_LIST_DIR}/../../prefix.cmake)
file(MAKE_DIRECTORY ${OUT})
if(SCREEN)
    set(screen_res ,screen)
    set(screen_src ${RT}/screen/screen.c)
    set(screen_flags -DCTIL_WIN_SYSTEM=0 -DCTIL_WIN_N=1 -DCTIL_SCREENS=1 -I${RT}/screen -I${RT}/window)
endif()
execute_process(COMMAND ${CTIL} --emit ${OUT}/${NAME}.c ${ctil_cache_args} ${ctil_prefix} -R ${host_res},nvrm${screen_res} ${INPUT}
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit failed (${rc}): ${err}${out}")
endif()
xspe_cc_build(${OUT}/${NAME}${host_exe}
    FLAGS -std=c99 -O2 -Wall -Wextra -Werror ${cc_prefix} ${host_inc} -I${RT}/nvrm ${screen_flags}
        -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function
        -Wno-unused-but-set-variable
    SOURCES ${RT}/nvrm/nvrm.c ${screen_src} ${host_src} ${OUT}/${NAME}.c
    LINK ${host_libs})
execute_process(COMMAND ${OUT}/${NAME}${host_exe} OUTPUT_VARIABLE run_out ERROR_VARIABLE run_err RESULT_VARIABLE rc)
message(STATUS "${run_out}${run_err}")
if(NOT rc EQUAL 0 OR "${run_out}" MATCHES "${NAME}: FAIL")
    message(FATAL_ERROR "${NAME} failed (${rc}):\n${run_out}${run_err}")
endif()
if(NOT "${run_out}" MATCHES "SKIP: " AND NOT "${run_out}" MATCHES "${NAME}: PASS")
    message(FATAL_ERROR "${NAME} did not report PASS or SKIP:\n${run_out}${run_err}")
endif()
