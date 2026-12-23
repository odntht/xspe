# SPDX-License-Identifier: GPL-3.0-or-later
# isel_spucache: AUTO-PAIR-TILINGS-OF (src/isel/autopair.lisp) through a search cache of its own, twice: the
# first evaluation searches once for two asks of one instruction list, the second evaluation searches none; two
# files kept, the plans and the rules of the term rewriter. tests/isel/spucache.lisp says what each run prints.
# cmake -DCTIL=<ctil> "-DINPUT=files..." -DOUT=<dir> -P spucache.cmake
cmake_minimum_required(VERSION 3.28)
# ctil's options from the test (-DCTIL_OPTS=@<file>, tests/CMakeLists.txt): ctil reads no environment variable
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/cache)
set(report "")
foreach(run 1 2)
    execute_process(COMMAND ${CTIL} --set "search-cache=${OUT}/cache" --eval ${INPUT} OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    file(GLOB kept ${OUT}/cache/*)
    list(LENGTH kept n)
    set(report "${report}${out}${err}[exit ${rc}] entries kept: ${n}\n")
endforeach()
set(line "for 2 instructions asked twice; the plans read back the same")
set(want "spu: searched 1 ${line}\n[exit 0] entries kept: 2\nspu: searched 0 ${line}\n[exit 0] entries kept: 2\n")
if(NOT report STREQUAL want)
    message(FATAL_ERROR "isel_spucache:\n${report}\nnot:\n${want}")
endif()
message("${report}")
