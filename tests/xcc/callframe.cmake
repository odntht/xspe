# SPDX-License-Identifier: GPL-3.0-or-later
# The calls' native frames of an ahead-of-time object (src/rec/aot.lisp): callframe.c run at -O0 and -O2, and with -O2
# through the other hosts' cbcaot where they are built (their objects are written, not run). On x86-64 the object
# holds the host's frame (`sub rsp, 40`) once, in the stub C enters by, not at each place control may reach, and no
# return that reads a pc back from the native stack (`mov rcx, [rsp + 8]`) to compare with r254; the calls that test the
# native stack's limit (`cmp rsp, [r10 + 0x830]`) are those of a cycle of calls and those through a pointer. chain.c is
# 1500 functions in a row, no cycle but the recursion that calls the first at every depth to the limit and past it:
# more than calls without a test may take.
# cmake -DXCC=... -DCBCAOT=... [-DCBCAOT_A64=...] [-DCBCAOT_RV64=...] -DLIBC=... -DSRC=callframe.c -DOUT=... -P callframe.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE "${OUT}")
file(MAKE_DIRECTORY "${OUT}")
foreach(o -O0 -O2)
    execute_process(COMMAND "${XCC}" ${o} -o "${OUT}/callframe${o}" "${SRC}"
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "xcc ${o} callframe.c failed (${rc}):\n${out}${err}")
    endif()
    execute_process(COMMAND "${OUT}/callframe${o}" OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0 OR NOT out STREQUAL "callframe ok\n")
        message(FATAL_ERROR "callframe${o} ended with ${rc}:\n${out}${err}")
    endif()
endforeach()

set(chain "#include <stdio.h>\n__attribute__((noinline)) static int f0(int a) { return a + 1; }\n")
foreach(k RANGE 1 1500)
    math(EXPR j "${k} - 1")
    string(APPEND chain "__attribute__((noinline)) static int f${k}(int a) { return f${j}(a) + 1; }\n")
endforeach()
string(APPEND chain "__attribute__((noinline)) static long down(int n)\n{\n\tlong r = n % 97 == 0 ? f1500(n) - n : 1501;\n\n"
    "\treturn n == 0 ? r - 1501 : (r != 1501) + down(n - 1);\n}\n"
    "int main(void) { long bad = down(9000); printf(\"chain %ld\\n\", bad); return bad != 0; }\n")
file(WRITE "${OUT}/chain.c" "${chain}")
execute_process(COMMAND "${XCC}" -O2 -o "${OUT}/chain" "${OUT}/chain.c" OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc chain.c failed (${rc}):\n${out}${err}")
endif()
execute_process(COMMAND "${OUT}/chain" OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
if(NOT rc EQUAL 0 OR NOT out STREQUAL "chain 0\n")
    message(FATAL_ERROR "chain ended with ${rc}:\n${out}${err}")
endif()

set(lib)
foreach(f start.c stdio.c sys.c malloc.c string.c ctype.c stdlib.c)
    list(APPEND lib "${LIBC}/${f}")
endforeach()
execute_process(COMMAND "${XCC}" -O2 --native --exe "${OUT}/callframe.cbc" "${SRC}" ${lib}
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc --native --exe callframe.c failed (${rc}):\n${out}${err}")
endif()
foreach(tool CBCAOT CBCAOT_A64 CBCAOT_RV64)
    if(${tool})
        execute_process(COMMAND "${${tool}}" "${OUT}/callframe.cbc" OUTPUT_FILE "${OUT}/${tool}.o"
            ERROR_VARIABLE err RESULT_VARIABLE rc)
        if(NOT rc EQUAL 0)
            message(FATAL_ERROR "${tool} failed on callframe.cbc (${rc}):\n${err}")
        endif()
    endif()
endforeach()
# the same code with its functions at other places (--place=N)
file(SHA256 "${OUT}/CBCAOT.o" plain)
foreach(n 1 2)
    execute_process(COMMAND "${CBCAOT}" --place=${n} "${OUT}/callframe.cbc" OUTPUT_FILE "${OUT}/place${n}.o"
        ERROR_VARIABLE err RESULT_VARIABLE rc)
    file(SHA256 "${OUT}/place${n}.o" placed)
    if(NOT rc EQUAL 0 OR placed STREQUAL plain)
        message(FATAL_ERROR "cbcaot --place=${n} ended with ${rc}, or moved nothing:\n${err}")
    endif()
    execute_process(COMMAND "${CBCAOT}" --place=${n} --exec "${OUT}/place${n}" "${OUT}/callframe.cbc"
        ERROR_VARIABLE err RESULT_VARIABLE rc)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "cbcaot --place=${n} --exec ended with ${rc}:\n${err}")
    endif()
    file(CHMOD "${OUT}/place${n}" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
    execute_process(COMMAND "${OUT}/place${n}" OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0 OR NOT out STREQUAL "callframe ok\n")
        message(FATAL_ERROR "callframe at place ${n} ended with ${rc}:\n${out}${err}")
    endif()
endforeach()
execute_process(COMMAND "${CBCAOT}" --place=65536 "${OUT}/callframe.cbc" OUTPUT_QUIET ERROR_VARIABLE err RESULT_VARIABLE rc)
if(rc EQUAL 0 OR NOT err MATCHES "--place=65536: takes a number from 0 to 65535")
    message(FATAL_ERROR "cbcaot --place=65536 ended with ${rc}:\n${err}")
endif()
file(READ "${OUT}/CBCAOT.o" hex HEX)
string(REGEX MATCHALL "4883ec28" frames "${hex}")
string(REGEX MATCHALL "488b4c2408" pcs "${hex}")
list(LENGTH frames nframes)
list(LENGTH pcs npcs)
if(NOT nframes EQUAL 1 OR NOT npcs EQUAL 0)
    message(FATAL_ERROR "the object holds the host's frame ${nframes} times (1 expected) and reads a return's pc from "
        "the native stack at ${npcs} places (0 expected)")
endif()
# guest memory's base is 0 in an image of the native memory mode: C's way in does not take it (mov r9, rsi right after the
# state's mov r10, rdi), its register holds a value of the bitcode. Any other image has another base, and is refused
string(FIND "${hex}" "4989fa4989f1" base)
string(FIND "${hex}" "4989fa" state)
if(state EQUAL -1)
    message(FATAL_ERROR "the object's way in from C does not take the state by mov r10, rdi")
endif()
if(NOT base EQUAL -1)
    message(FATAL_ERROR "the object takes guest memory's base from C")
endif()
execute_process(COMMAND "${XCC}" -O2 --exe "${OUT}/own.cbc" "${SRC}" ${lib}
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "xcc --exe callframe.c failed (${rc}):\n${out}${err}")
endif()
execute_process(COMMAND "${CBCAOT}" "${OUT}/own.cbc" OUTPUT_FILE "${OUT}/own.o" ERROR_VARIABLE err RESULT_VARIABLE rc)
if(rc EQUAL 0 OR NOT err MATCHES "the image is in the bitcode's own memory")
    message(FATAL_ERROR "cbcaot on an image without --native ended with ${rc}:\n${err}")
endif()
# C's way in, and a frame made again, run the code at rax by a call whose return comes right after it (call rax; pop rax),
# so that each return of the object has its call
string(REGEX MATCHALL "ffd058" ways "${hex}")
list(LENGTH ways nways)
if(NOT nways EQUAL 1)
    message(FATAL_ERROR "the object calls a frame's code from ${nways} places (1 expected)")
endif()
# r255 stays in one host register over calls and returns: the state has it only around the calls into C and in the stubs
string(REGEX MATCHALL "4[9d]8[9b][89ab][2a]f8070000" sps "${hex}")
list(LENGTH sps nsps)
if(nsps GREATER 400)
    message(FATAL_ERROR "the object moves r255 to or from the state at ${nsps} places (at most 400 expected)")
endif()
string(REGEX MATCHALL "493ba230080000" tests "${hex}")
list(LENGTH tests ntests)
if(ntests EQUAL 0 OR ntests GREATER 100)
    message(FATAL_ERROR "${ntests} calls test the native stack's limit (1 to 100 expected: 39 are recursive or through "
        "a pointer, of 227)")
endif()
