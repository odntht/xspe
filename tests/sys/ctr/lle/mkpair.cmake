# SPDX-License-Identifier: GPL-3.0-or-later
# A program for each CPU as a FIRM: SRC/<PROG>9.s (ARMv5TE) and SRC/<PROG>11.s (ARMv6K) to OUT/<PROG>.firm (mkfirm.py), with no
# linker: each reaches its own words pc-relative. -DMC= -DOBJCOPY= -DPY= -DSRC= -DOUT= -DPROG=
cmake_minimum_required(VERSION 3.28)
function(run)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN}: ${rc}\n${out}${err}")
    endif()
endfunction()
file(MAKE_DIRECTORY ${OUT})
foreach(half "9;armv5te" "11;armv6k")
    list(GET half 0 n)
    list(GET half 1 arch)
    run(${MC} --triple=${arch}-none-eabi -filetype=obj -o ${OUT}/${PROG}${n}.o ${SRC}/${PROG}${n}.s)
    run(${OBJCOPY} -O binary --only-section=.text ${OUT}/${PROG}${n}.o ${OUT}/${PROG}${n}.bin)
endforeach()
run(${PY} ${SRC}/mkfirm.py ${OUT}/${PROG}.firm ${OUT}/${PROG}9.bin ${OUT}/${PROG}11.bin)
