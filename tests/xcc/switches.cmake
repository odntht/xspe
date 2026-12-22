# SPDX-License-Identifier: GPL-3.0-or-later
# Switches as jumps by a table in cbcaot's object (tools/cbcaot/switch.lisp): switches.c prints the same at -O0, at -O2 and
# built by the host's compiler; and each of its functions has as many jumps by a table as it should (switches.py).
# steps has two: a switch in a loop, and one inside it after a division.
# cmake -DXCC=... -DCBCAOT=... -DCC=... -DOBJDUMP=... -DPYTHON=... -DLIBC=<tools/xcc/libc> -DSRC=switches.c -DCHECK=switches.py
#       -DOUT=<dir> -P switches.cmake
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY "${OUT}")

function(run out)
    execute_process(COMMAND ${ARGN} OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 120)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN} failed (rc=${rc}):\n${o}${e}")
    endif()
    set(${out} "${o}" PARENT_SCOPE)
endfunction()

run(ignored "${CC}" -std=c11 -w "${SRC}" -o "${OUT}/switches_cc")
run(want "${OUT}/switches_cc")
foreach(opt -O0 -O2)
    run(ignored "${XCC}" ${opt} -o "${OUT}/switches${opt}" "${SRC}")
    run(got "${OUT}/switches${opt}")
    if(NOT got STREQUAL want)
        message(FATAL_ERROR "xcc ${opt} and the host's compiler differ:\n  xcc:\n${got}\n  cc:\n${want}")
    endif()
endforeach()
set(lib)
foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
    list(APPEND lib "${LIBC}/${f}")
endforeach()
run(ignored "${XCC}" -O2 --native --exe "${OUT}/switches.cbc" "${SRC}" ${lib})
execute_process(COMMAND "${CBCAOT}" "${OUT}/switches.cbc" OUTPUT_FILE "${OUT}/switches.o" ERROR_VARIABLE e RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "cbcaot failed on switches.cbc (${rc}):\n${e}")
endif()
run(listing "${OBJDUMP}" -d --no-show-raw-insn "${OUT}/switches.o")
file(WRITE "${OUT}/switches.txt" "${listing}")
run(ignored "${PYTHON}" "${CHECK}" "${OUT}/switches.txt" dense=1 around=1 ends=1 wide=1 letters=1 steps=2 chain=1 mixed=1 floats=1
    floats_go_on=1 floats_apart=0 apart=0)
