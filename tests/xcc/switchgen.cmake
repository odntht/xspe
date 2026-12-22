# SPDX-License-Identifier: GPL-3.0-or-later
# Random programs whose floats live over switches (switchgen.py), at -O0, at -O2 and by the host's compiler: the same output.
# cmake -DXCC=... -DCC=... -DPYTHON=... -DGEN=switchgen.py -DOUT=<dir> -P switchgen.cmake
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY "${OUT}")

function(run out)
    execute_process(COMMAND ${ARGN} OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 120)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN} failed (rc=${rc}):\n${o}${e}")
    endif()
    set(${out} "${o}" PARENT_SCOPE)
endfunction()

foreach(seed RANGE 1 12)
    run(program "${PYTHON}" "${GEN}" ${seed})
    file(WRITE "${OUT}/${seed}.c" "${program}")
    # two compilers may join a product and a sum into one rounding, or not
    run(ignored "${CC}" -std=c11 -w -ffp-contract=off "${OUT}/${seed}.c" -o "${OUT}/${seed}_cc")
    run(want "${OUT}/${seed}_cc")
    foreach(opt -O0 -O2)
        run(ignored "${XCC}" ${opt} -o "${OUT}/${seed}${opt}" "${OUT}/${seed}.c")
        run(got "${OUT}/${seed}${opt}")
        if(NOT got STREQUAL want)
            message(FATAL_ERROR "seed ${seed}: xcc ${opt} and the host's compiler differ:\n  xcc:\n${got}\n  cc:\n${want}")
        endif()
    endforeach()
endforeach()
