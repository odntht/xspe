# SPDX-License-Identifier: GPL-3.0-or-later
# A program that gives the RSX draws of its own, their commands and programs made by rsxcode.lisp and its own Lisp file with
# the build's plans for the RSX, run headless in the PS3 kit of this build: NAME draw (two triangles, draw.c: it counts their
# pixels itself) or whole (whole numbers in the chip's floats, whole.c)
# or texture (kills and texture samples, texture.c) or path (the ways of a real picture's draws, path.c) or screen (a
# machine's screen from its rules, screen.c).
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DLLD=<ld.lld> -DSRC=<source> -DOUT=<dir> -DKIT=<PS3 kit>
#       -DNAME=draw|whole|texture|path|screen "-DRSX=<the files of core, of the RSX, of grv and its back end, with the plans>" [-DFLASH=<a PS3's dev_flash>]
#       [-DWAIT=<ms the last picture stays>] [-DEACH=1 (draw: each method is a list of its own)] [-DFIRST=<n> (texture: from draw n on)]
#       [-DLIBRARY=<a C file of library_state[], a list to run before all others>] [-DBUILD_ONLY=ON]
#       [-DLISP=<Lisp files, lowered and linked with it>] [-DPICTURE=<screen: a C file of what the machine shows>] -P draw.cmake
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT}/fs)
set(rt ${SRC}/tools/ctil/resolute)
if(NOT WAIT)
    set(WAIT 0)
endif()
if(NOT EACH)
    set(EACH 0)
endif()
set(library)
if(STUCK)
    set(library -DDRAW_STUCK)
endif()
if(FIRST)
    list(APPEND library -DDRAW_FIRST=${FIRST})
endif()
if(LIBRARY)
    list(APPEND library "-DDRAW_LIBRARY=\"${LIBRARY}\"")
endif()
if(PICTURE)
    list(APPEND library "-DSCREEN_PICTURE=\"${PICTURE}\"")
endif()
set(lisp_c)
if(LISP)
    set(lisp_c ${OUT}/lisp.c)
    execute_process(COMMAND ${CTIL} ${CTIL_OPTS} --emit ${lisp_c} -R lv2 ${LISP} RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "ctil --emit of the program's Lisp failed (${rc}): ${err}")
    endif()
    list(APPEND library -Wno-unused-variable -Wno-unused-label -Wno-unused-parameter -Wno-unused-function -Wno-unused-but-set-variable)
endif()
file(WRITE ${OUT}/lv2parts.h "#define CTIL_LV2_PARTS {0u,1u}\n")
xspe_lv2_generate(${OUT}/${NAME}code.h ${CTIL} "${CTIL_OPTS}" ${SRC} "" "" "${RSX};${CMAKE_CURRENT_LIST_DIR}/rsxcode.lisp;${CMAKE_CURRENT_LIST_DIR}/${NAME}code.lisp")
xspe_lv2_program(${OUT}/${NAME}.elf ${CTIL} "${CTIL_OPTS}" ${CC} ${LLD} ${SRC}
    -DCTIL_PREFIX=kit -DCTIL_ONE_THREAD -DCTIL_WINDOW_LV2 -DCTIL_WINDOW_NO_VULKAN -DCTIL_AUDIO_NONE -DCTIL_INPUT_NONE
    -DCTIL_MEM_WINDOW=0x100000u -DPROBE_WAIT_MS=${WAIT}u -DSURFACE_MS=${WAIT}u -DLIMIT_S=90u -DDRAW_EACH=${EACH} ${library} -fno-builtin -I${rt}/common -I${rt}/unix
    -I${OUT} -isystem ${rt}/common/inc
    -- ${rt}/lv2/lv2.c ${rt}/lv2/lv2rt.c ${rt}/lv2/scrlv2.c ${rt}/window/winlv2.c ${lisp_c}
    ${CMAKE_CURRENT_LIST_DIR}/${NAME}.c)
if(BUILD_ONLY)
    return()
endif()
set(flash)
if(FLASH)
    set(flash --flash ${FLASH})
endif()
execute_process(COMMAND ${CMAKE_COMMAND} -E env --unset=DISPLAY --unset=WAYLAND_DISPLAY XDG_DATA_HOME=${OUT}/data
        ${KIT} --headless --deterministic --audio none --input-dev none --fs-root ${OUT}/fs ${flash} --tty ${OUT}/tty.log
        ${OUT}/${NAME}.elf
    OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc TIMEOUT 100)
file(WRITE ${OUT}/log.txt "${out}${err}")
set(tty "")
if(EXISTS ${OUT}/tty.log)
    file(READ ${OUT}/tty.log tty)
endif()
if(NOT rc EQUAL 0 OR NOT tty MATCHES "${NAME}: PASS\n")
    message(FATAL_ERROR "the program did not end well (${rc}); see ${OUT}/log.txt\n${tty}")
endif()
message("${tty}PASS")
