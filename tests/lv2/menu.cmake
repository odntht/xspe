# SPDX-License-Identifier: GPL-3.0-or-later
# menu.c: a menu and the program that it starts, each run once in our PS3 kit, which says what a program would start
# (src/sys/ps3/lv2/prx4user.lisp). LISP: the host functions in Lisp and what they load (fileshost.lisp behind them).
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       -DLISP=<files> [-DFLASH=<a PS3's dev_flash>] -P menu.cmake
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/fs/app_home)
set(rt ${SRC}/tools/ctil/resolute)
file(WRITE ${OUT}/lv2parts.h "#define CTIL_LV2_PARTS {0x0u,1u},{0x02000000u,1u}\n")
execute_process(COMMAND ${CTIL} ${CTIL_OPTS} --emit ${OUT}/lisp.c -R lv2 ${LISP} RESULT_VARIABLE rc ERROR_VARIABLE err)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "ctil --emit of the host functions failed (${rc}): ${err}")
endif()
foreach(which menu kit hang)
    set(defs "-DLV2_PROGRAM=\"/app_home/bar.self\"")
    if(NOT which STREQUAL "menu")
        set(defs -DSECOND "-DLV2_PROGRAM=\"/app_home/kit.gba.self\"")
    endif()
    if(which STREQUAL "hang")
        list(APPEND defs -DHANG)
    endif()
    xspe_lv2_program(${OUT}/${which}.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC}
        -isystem ${rt}/common/inc -I${rt}/unix -I${rt}/common -I${CMAKE_CURRENT_LIST_DIR} -fno-builtin
        -DCTIL_PREFIX=kit "-DCTIL_ENV_PREFIX=\"KIT_\"" -DCTIL_ONE_THREAD -DCTIL_WINDOW_NO_VULKAN -DCTIL_AUDIO_NONE
        -DCTIL_INPUT_NONE -DCTIL_MEM_WINDOW=0x40000000u -DCTIL_LV2_LISP_HOST -Wno-unused-variable -Wno-unused-label
        -Wno-unused-parameter -Wno-unused-function -Wno-unused-but-set-variable ${defs}
        -- ${rt}/lv2/lv2.c ${rt}/lv2/lv2rt.c ${OUT}/lisp.c ${CMAKE_CURRENT_LIST_DIR}/menu.c)
endforeach()
file(COPY_FILE ${OUT}/menu.elf ${OUT}/fs/app_home/bar.self)
file(COPY_FILE ${OUT}/kit.elf ${OUT}/fs/app_home/kit.gba.self)
file(WRITE ${OUT}/fs/app_home/bar.txt "--the menu's\n")
file(WRITE ${OUT}/fs/app_home/kit.gba.txt "--saves  here\n")
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
# one run of WHICH, which ends with STATUS: the kit prints ASKS, and the program's log LOG matches SAYS
function(run which status asks log says)
    execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/data
            ${KIT} --no-gpu --deterministic --fs-root ${OUT}/fs ${flash} --tty ${OUT}/${which}.tty ${OUT}/${which}.elf
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 60)
    file(WRITE ${OUT}/${which}.txt "${out}${err}")
    if(NOT rc EQUAL 0 OR NOT "${out}${err}" MATCHES "process exit ${status}\n")
        message(FATAL_ERROR "the ${which} failed (${rc}); see ${OUT}/${which}.txt")
    endif()
    if(NOT "${out}${err}" MATCHES "${asks}")
        message(FATAL_ERROR "the ${which} did not ask for what it should (${asks}); see ${OUT}/${which}.txt")
    endif()
    file(READ ${OUT}/fs/app_home/${log} text)
    string(REGEX REPLACE "(^|\n)\\[ *[0-9]+\\.[0-9][0-9][0-9]\\] " "\\1" text "${text}")
    if(NOT text MATCHES "${says}")
        message(FATAL_ERROR "${log} does not say what it should:\n${text}")
    endif()
endfunction()
run(menu 0 "exitspawn of /app_home/kit.gba.self \\[games/a game.gba\\] \\[--scale\\] \\[2\\]:" bar.log
    "the menu: PASS\nkit: starts /app_home/kit.gba.self\n$")
run(kit 0 "exitspawn of /app_home/bar.self:" kit.gba.log
    "an option: --saves\nan option: here\nthe kit: PASS\nkit: the run is over, status 0\nkit: starts /app_home/bar.self\n$")
# a part that never closes: after 5 seconds the program ends, and the system's menu is there
run(hang 70 "process exit 70\n" kit.gba.log
    "kit: closes what never closes\nkit: the next program did not come in 5 seconds: this one ends\n$")
# the kit left the menu's log alone
file(READ ${OUT}/fs/app_home/bar.log text)
if(NOT text MATCHES "the menu: PASS")
    message(FATAL_ERROR "the menu's log is not there any more:\n${text}")
endif()
message(STATUS "PASS")
