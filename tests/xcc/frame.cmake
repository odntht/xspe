# SPDX-License-Identifier: GPL-3.0-or-later
# xcc's frame words (tools/xcc/src/opt.lisp, opt-pass-stack-stores): in frame.c's dead, every frame offset stored to
# is loaded from, and -O2 prints what -O0 prints.
# cmake -DXCC=... -DSRC=<tests/xcc/frame.c> -DOUT=<dir> -P frame.cmake
cmake_minimum_required(VERSION 3.28)
file(MAKE_DIRECTORY "${OUT}")
foreach(o O0 O2)
    execute_process(COMMAND "${XCC}" -${o} -o "${OUT}/frame_${o}" "${SRC}" RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "xcc -${o} failed (${rc}):\n${err}")
    endif()
    execute_process(COMMAND "${OUT}/frame_${o}" RESULT_VARIABLE rc OUTPUT_VARIABLE run_${o} ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "frame_${o} failed (${rc}):\n${err}")
    endif()
endforeach()
if(NOT run_O0 STREQUAL run_O2)
    message(FATAL_ERROR "-O0 and -O2 differ:\n${run_O0}\n---\n${run_O2}")
endif()

# printf is left out of the listing's unit by a stub: only dead is read
file(WRITE "${OUT}/stub.c" "int printf(const char *f, ...) { (void)f; return 0; }\n")
execute_process(COMMAND "${XCC}" -O2 --bitcode "${SRC}" "${OUT}/stub.c"
    RESULT_VARIABLE rc OUTPUT_VARIABLE bc ERROR_VARIABLE err)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc --bitcode failed (${rc}):\n${err}")
endif()
string(REGEX MATCH "\ndead:\n[^:]*" body "\n${bc}")
if(NOT body)
    message(FATAL_ERROR "no function dead in the listing")
endif()
string(REGEX MATCHALL "st(8|16|32|64) r[0-9]+, [0-9]+\\(r255\\)" stores "${body}")
if(NOT stores)
    message(FATAL_ERROR "dead stores nothing to the frame, so this checks nothing:\n${body}")
endif()
foreach(s ${stores})
    string(REGEX REPLACE ".*, ([0-9]+)\\(r255\\)" "\\1" at "${s}")
    # offset 0 is the link register's, loaded by the epilogue
    if(NOT body MATCHES "ld(8|16|32|64) r[0-9]+, ${at}\\(r255\\)")
        message(FATAL_ERROR "`${s}` stays, and nothing loads ${at}(r255):\n${body}")
    endif()
endforeach()
