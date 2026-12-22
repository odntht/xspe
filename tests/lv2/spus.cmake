# SPDX-License-Identifier: GPL-3.0-or-later
# SPUs of a group that write into each other's local store as they start (spus.c, its SPU program spucode.lisp), made as
# the kit for LV2 is and run in the PS3 kit of this build: on the deterministic scheduler, the same every time, and TIMES
# times on host threads, where the host decides which SPU comes first.
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       "-DSPU=<the files of the core and of the SPU's description>" [-DTIMES=<n>] [-DFLASH=<a PS3's dev_flash>]
#       -P spus.cmake
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
xspe_lv2_generate(${OUT}/spucode.h ${CTIL} "${CTIL_OPTS}" ${SRC} what spus "${SPU};${CMAKE_CURRENT_LIST_DIR}/spucode.lisp")
xspe_lv2_program(${OUT}/spus.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC} -- ${CMAKE_CURRENT_LIST_DIR}/spus.c)
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
if(NOT TIMES)
    set(TIMES 5)
endif()
foreach(i RANGE ${TIMES})
    set(d ${OUT}/${i})
    file(MAKE_DIRECTORY ${d})
    set(how)
    set(name "host threads, run ${i}")
    if(i EQUAL 0)
        set(how --deterministic)
        set(name "deterministic")
    endif()
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${d}/data
            ${KIT} --no-gpu ${how} --fs-root ${d}/fs ${flash} --tty ${d}/tty.log ${OUT}/spus.elf
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    file(WRITE ${d}/log.txt "${out}${err}")
    set(tty "")
    if(EXISTS ${d}/tty.log)
        file(READ ${d}/tty.log tty)
    endif()
    if(NOT rc EQUAL 0 OR NOT tty MATCHES "spus: PASS\n$")
        message(FATAL_ERROR "${name}: the kit ended with ${rc} and the program said:\n${tty}see ${d}/log.txt\n${err}")
    endif()
    message("${name}: PASS")
endforeach()
