# SPDX-License-Identifier: GPL-3.0-or-later
# opt-pass-ld-sink (tools/xcc/src/opt.lisp): the ldsink programs print the same at -O1 and -O2 as built by the host's compiler.
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY "${OUT}")

function(run out)
    execute_process(COMMAND ${ARGN} OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 120)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN} failed (rc=${rc}):\n${o}${e}")
    endif()
    set(${out} "${o}" PARENT_SCOPE)
endfunction()

foreach(n "" 2 3)
    run(ignored "${CC}" -std=c11 -w "${SRC}/ldsink${n}.c" -o "${OUT}/ldsink${n}_cc")
    run(want "${OUT}/ldsink${n}_cc")
    foreach(opt -O1 -O2)
        run(ignored "${XCC}" ${opt} -o "${OUT}/ldsink${n}${opt}" "${SRC}/ldsink${n}.c")
        run(got "${OUT}/ldsink${n}${opt}")
        if(NOT got STREQUAL want)
            message(FATAL_ERROR "ldsink${n}.c: xcc ${opt} and the host's compiler differ:\n  xcc:\n${got}\n  cc:\n${want}")
        endif()
    endforeach()
endforeach()
