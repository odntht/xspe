# SPDX-License-Identifier: GPL-3.0-or-later
# isel_satkept: the solver's answers in the build's search cache (src/isel/prove.lisp, AIG-SAT-MEMO). The questions
# and searches of satkept.lisp print the same, answers, counts and plans, with no cache, with an empty one, with a
# full one, and under ctil --cache-verify; the counts of what the cache gave are said on stderr. An entry with one
# letter changed, or cut short, is refused by name, solved again and written over. A whole entry with a wrong answer
# stops ctil, the file named: under --cache-verify any, and in any run one that its name puts in the sample. The first
# is met in a worker whose errors are refusals, where it must stop ctil all the same.
# Another ctil with the same solver finds the answers: another tree's (ctil_moved), and one whose solver has other plans
# for its loops (ctil3), as another machine's has, for the plans are not in the name. The digest of the solver's C in its
# table is that of some C, and another one for another C.
# cmake -DCTIL=<ctil> -DMOVED=<ctil_moved> [-DOTHER=<ctil3> "-DENGINES=<its solver's C>;<ctil's>"] "-DINPUT=files..."
#       -DOUT=<dir> -P satkept.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/cache ${OUT}/runs)
# one run of BIN with the search cache DIR, the setting forge FORGE and --eval's options ARGN: its stdout in OUT_<var>,
# stderr in ERR_<var>, and its exit status, which must be WANT
function(run var bin dir forge want)
    execute_process(COMMAND ${bin} ${CTIL_OPTS} --workers 2 --set "search-cache=${dir}" --set "forge=${forge}"
            --eval ${ARGN} ${INPUT}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    if(NOT rc EQUAL want)
        message(FATAL_ERROR "isel_satkept, ${var}: exit ${rc}, not ${want}\n${out}${err}")
    endif()
    message("${var}: ${err}")
    set(OUT_${var} "${out}" PARENT_SCOPE)
    set(ERR_${var} "${err}" PARENT_SCOPE)
endfunction()
# run VAR printed what the run with no cache did, but for the question of 10 bits (whose A is chosen by its name, so
# another solver has another), and said REGEX on stderr
function(same var regex)
    string(REGEX REPLACE "\n10 bits, [^\n]*" "" got "${OUT_${var}}")
    string(REGEX REPLACE "\n10 bits, [^\n]*" "" want "${OUT_none}")
    if(NOT got STREQUAL want OR (NOT var STREQUAL other AND NOT OUT_${var} STREQUAL OUT_none))
        message(FATAL_ERROR "isel_satkept, ${var}: it prints\n${OUT_${var}}and with no cache\n${OUT_none}")
    endif()
    if(NOT ERR_${var} MATCHES "${regex}")
        message(FATAL_ERROR "isel_satkept, ${var}: stderr has no '${regex}':\n${ERR_${var}}")
    endif()
endfunction()
set(some "[1-9][0-9]*")

if(ENGINES)
    string(SHA256 none "")
    foreach(c ${ENGINES})
        file(STRINGS ${c} table REGEX "^const struct ctil_engine ctil_engine_satcore = ")
        string(REGEX REPLACE "^.*\"satcore.lisp\", \"[0-9a-f]+\", \"([0-9a-f]+)\", CTIL_ENGINE_BUILD,.*$" "\\1" digest "${table}")
        if(NOT digest MATCHES "^[0-9a-f]+$" OR digest STREQUAL none)
            message(FATAL_ERROR "isel_satkept: ${c} has not the digest of its C: ${table}")
        endif()
        list(APPEND digests ${digest})
    endforeach()
    list(REMOVE_DUPLICATES digests)
    list(LENGTH digests n)
    if(NOT n EQUAL 2)
        message(FATAL_ERROR "isel_satkept: two solvers of other C have one digest: ${digests}")
    endif()
endif()

run(none ${CTIL} "" "" 0)
if(NOT OUT_none MATCHES "[78] bits, 1000 conflicts: unknown 1000 .*7 bits, no limit: unsat ")
    message(FATAL_ERROR "isel_satkept: the questions are not the ones meant:\n${OUT_none}")
endif()
if(ERR_none MATCHES "solver answers")
    message(FATAL_ERROR "isel_satkept: answers kept with no cache:\n${ERR_none}")
endif()
run(empty ${CTIL} ${OUT}/cache "" 0)
same(empty "gave 0 solver answers proved and 0 out of budget [^\n]* keeps ${some} more")
run(full ${CTIL} ${OUT}/cache "" 0)
same(full "gave ${some} solver answers proved and ${some} out of budget \\(${some} solved again: the same\\), and keeps 0 more")

# damaged: the entry of the first question (1000 conflicts, out of budget), one that is not solved again
file(GLOB entry ${OUT}/cache/sat-*-1000)
list(LENGTH entry n)
if(NOT n EQUAL 1)
    message(FATAL_ERROR "isel_satkept: ${n} entries of 1000 conflicts, not 1: ${entry}")
endif()
file(READ ${entry} whole)
string(REPLACE " unknown " " unsat " changed "${whole}")
string(SUBSTRING "${whole}" 0 90 cut)
foreach(damage changed cut)
    file(WRITE ${entry} "${${damage}}")
    run(${damage} ${CTIL} ${OUT}/cache "" 0)
    same(${damage} "refused: [^\n]*sat-[0-9a-f]+-1000 is not a whole answer[^\n]*\n.* keeps 1 more")
    file(READ ${entry} now)
    if(NOT now STREQUAL whole)
        message(FATAL_ERROR "isel_satkept, ${damage}: the entry was not written over: ${now}")
    endif()
endforeach()

# other ctils: the same solver in another tree's ctil, and in one whose C has other plans of its loops
run(moved ${MOVED} ${OUT}/cache "" 0)
same(moved "gave ${some} solver answers proved and ${some} out of budget [^\n]* keeps 0 more")
if(OTHER)
    run(other ${OTHER} ${OUT}/cache "" 0)
    same(other "gave ${some} solver answers proved and ${some} out of budget [^\n]* keeps 0 more")
endif()

# --cache-verify: every answer solved again. It checks a kept run, so one is kept first
run(kept ${CTIL} ${OUT}/cache "" 0 --cache ${OUT}/runs)
run(verify ${CTIL} ${OUT}/cache "" 0 --cache ${OUT}/runs --cache-verify)
same(verify "gave (${some}) solver answers proved and (${some}) out of budget \\((${some}) solved again")
string(REGEX MATCH "gave (${some}) solver answers proved and (${some}) out of budget \\((${some}) solved again" m "${ERR_verify}")
math(EXPR all "${CMAKE_MATCH_1} + ${CMAKE_MATCH_2}")
if(NOT all EQUAL CMAKE_MATCH_3)
    message(FATAL_ERROR "isel_satkept: --cache-verify solved ${CMAKE_MATCH_3} of ${all} answers again")
endif()

# a wrong answer in a whole entry; then a folder that takes no file: ctil stops there too
run(believed ${CTIL} ${OUT}/cache any 0)
if(NOT OUT_believed MATCHES "[78] bits, 1000 conflicts: unsat 7 7\n")
    message(FATAL_ERROR "isel_satkept: the wrong entry was not read, so the check of it says nothing:\n${OUT_believed}")
endif()
run(caught ${CTIL} ${OUT}/cache "" 1 --cache ${OUT}/runs --cache-verify)
run(sampled ${CTIL} ${OUT}/cache sample 1)
foreach(var caught sampled)
    if(NOT ERR_${var} MATCHES "prove: [^\n]*/cache/sat-[0-9a-f]+-[0-9]+ holds [^\n]* and the solver gives ")
        message(FATAL_ERROR "isel_satkept, ${var}: ctil did not stop at the wrong answer with its file named:\n${ERR_${var}}")
    endif()
endforeach()
run(nowhere ${CTIL} ${OUT}/none "" 1)
if(NOT ERR_nowhere MATCHES "%cache-write: cannot write [^\n]*/none/sat-" OR OUT_nowhere MATCHES "refused")
    message(FATAL_ERROR "isel_satkept, nowhere: ctil did not stop at a file it cannot write:\n${OUT_nowhere}${ERR_nowhere}")
endif()
