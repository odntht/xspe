# SPDX-License-Identifier: GPL-3.0-or-later
# What a block is followed by in cbcaot's object (src/rec/aot.lisp, aot-after): chains.c prints the same at -O0, at -O2 and
# built by the host's compiler; and no jump forward in its functions goes to a block that could stand behind it, and none to
# a short return (chains.py).
# cmake -DXCC=... -DCBCAOT=... -DCC=... -DOBJDUMP=... -DPYTHON=... -DLIBC=<tools/xcc/libc> -DSRC=chains.c -DCHECK=chains.py
#       -DOUT=<dir> -P chains.cmake
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY "${OUT}")

function(run out)
    execute_process(COMMAND ${ARGN} OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 120)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN} failed (rc=${rc}):\n${o}${e}")
    endif()
    set(${out} "${o}" PARENT_SCOPE)
endfunction()

run(ignored "${CC}" -std=c11 -w "${SRC}" -o "${OUT}/chains_cc")
run(want "${OUT}/chains_cc")
foreach(opt -O0 -O2)
    run(ignored "${XCC}" ${opt} -o "${OUT}/chains${opt}" "${SRC}")
    run(got "${OUT}/chains${opt}")
    if(NOT got STREQUAL want)
        message(FATAL_ERROR "xcc ${opt} and the host's compiler differ:\n  xcc:\n${got}\n  cc:\n${want}")
    endif()
endforeach()
set(lib)
foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
    list(APPEND lib "${LIBC}/${f}")
endforeach()
run(ignored "${XCC}" -O2 --native --exe "${OUT}/chains.cbc" "${SRC}" ${lib})
execute_process(COMMAND "${CBCAOT}" "${OUT}/chains.cbc" OUTPUT_FILE "${OUT}/chains.o" ERROR_VARIABLE e RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "cbcaot failed on chains.cbc (${rc}):\n${e}")
endif()
run(listing "${OBJDUMP}" -d --no-show-raw-insn "${OUT}/chains.o")
file(WRITE "${OUT}/chains.txt" "${listing}")
run(ignored "${PYTHON}" "${CHECK}" "${OUT}/chains.txt" own_end meet cases long_run loop again arms main)
