# SPDX-License-Identifier: GPL-3.0-or-later
# A save state in the control mode, by the scheduler the run's guest threads have (src/run/machine.lisp, state-refused-p;
# this machine's machine-deterministic-p): on host threads (-DHOST=ON, XSPE_THREADS_HOST) a save and a load are refused by
# name and no file is written; with --deterministic, or in a build without host threads, the state is saved and loaded.
# The run's first line says the same scheduler. On Windows a state does not hold the wide space yet, and this machine has
# one: there the save is refused by that name too, and no file is written. The program is load.cmake's (mkxsx.c, built
# with CC).
# cmake -DCC=... -DKIT=... -DSRC=<tests/sys/xsx> -DOUT=... -DNAME=... -DHOST=ON|OFF -P state.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
execute_process(COMMAND ${CC} -std=c99 -O1 -o ${OUT}/mkxsx ${SRC}/mkxsx.c RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "${SRC}/mkxsx.c does not build")
endif()
execute_process(COMMAND ${OUT}/mkxsx ${OUT} RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "mkxsx failed")
endif()
file(WRITE ${OUT}/commands "save own.state\nload own.state\nquit\n")
foreach(det "" "--deterministic")
    file(REMOVE ${OUT}/own.state)
    execute_process(COMMAND ${KIT} --no-gpu --headless --control ${det} ${OUT}/${NAME} WORKING_DIRECTORY ${OUT}
        INPUT_FILE ${OUT}/commands OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    if(HOST AND det STREQUAL "")
        set(wants "guest threads on host threads"
            "error: save needs the deterministic scheduler, and this run's guest threads are host threads: run it with --deterministic"
            "error: load needs the deterministic scheduler, and this run's guest threads are host threads: run it with --deterministic")
        set(file FALSE)
    elseif(CMAKE_HOST_WIN32)
        set(wants "guest threads on the deterministic scheduler"
            "state: this run has a wide space, which a state on Windows does not hold yet: not saved"
            "error: the state was not saved (-4)" "error: the state was not loaded (-2)")
        set(file FALSE)
    else()
        set(wants "guest threads on the deterministic scheduler" "ok saved frame " "ok loaded frame ")
        set(file TRUE)
    endif()
    foreach(want ${wants})
        string(FIND "${out}${err}" "${want}" at)
        if(at LESS 0)
            message(FATAL_ERROR "${NAME} ${det} (host threads ${HOST}): no \"${want}\", exit ${rc}:\n${out}${err}")
        endif()
    endforeach()
    if(file AND NOT EXISTS ${OUT}/own.state OR NOT file AND EXISTS ${OUT}/own.state)
        message(FATAL_ERROR "${NAME} ${det} (host threads ${HOST}): a state's file is there or not, wanted ${file}")
    endif()
endforeach()
message("a state is refused by name, or saved and loaded, by the scheduler and the host")
