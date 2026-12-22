# SPDX-License-Identifier: GPL-3.0-or-later
# Divisions at every width (divwidths.c): xcc's program, with the runtime and standalone (-O0 and -O2), prints what the
# host's C compiler's does. A standalone program has no interpreter: what its object does not divide itself is divided by
# the stub tools/cbcaot/elfstandalone.lisp writes, which on AArch64 is every division. With RUN, a command that runs an
# AArch64 program (tests/xcc/a64run-adb.sh SERIAL, qemu-aarch64), and CBCAOT_A64, that one too
# cmake -DXCC=... -DCC=... -DSRC=divwidths.c -DOUT=<dir> [-DCBCAOT_A64=... -DLIBC=<tools/xcc/libc> -DRUN=...] -P divwidths.cmake
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY "${OUT}")

function(run out)
    execute_process(COMMAND ${ARGN} OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        list(JOIN ARGN " " line)
        message(FATAL_ERROR "${line} ended with ${rc}:\n${o}${e}")
    endif()
    set(${out} "${o}" PARENT_SCOPE)
endfunction()

run(ignored "${CC}" -O1 -o "${OUT}/cc" "${SRC}")
run(want "${OUT}/cc")
foreach(how "-O0" "-O2" "-O0;--standalone" "-O2;--standalone")
    string(REPLACE ";" "" name "xcc${how}")
    run(ignored "${XCC}" ${how} -o "${OUT}/${name}" "${SRC}")
    run(got "${OUT}/${name}")
    if(NOT got STREQUAL want)
        message(FATAL_ERROR "${name} and the host's compiler differ:\n${got}\n${want}")
    endif()
endforeach()
if(RUN AND CBCAOT_A64)
    separate_arguments(RUN UNIX_COMMAND "${RUN}")
    run(ignored "${XCC}" -t aarch64-aapcs -O2 --standalone --cbcaot-a64 "${CBCAOT_A64}" --libc-dir "${LIBC}" -o "${OUT}/a64" "${SRC}")
    run(got ${RUN} "${OUT}/a64")
    string(REPLACE "\r" "" got "${got}")
    if(NOT got STREQUAL want)
        message(FATAL_ERROR "the AArch64 program and the host's compiler differ:\n${got}\n${want}")
    endif()
endif()
