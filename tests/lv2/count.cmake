# SPDX-License-Identifier: GPL-3.0-or-later
# A call of LV2 with another number of arguments than src/os/lv2/svc.lisp declares does not compile, and the compiler names
# the call; with its own number it does (count.c). And every C file of the LV2 host compiles, the window's too: so each call
# that one of them makes is declared. A word of memory is no call. Needs no kit and no linker.
# cmake -DCTIL=<ctil> [-DCTIL_OPTS=@<file>] -DCC=<clang> -DSRC=<source> -DOUT=<dir> -P count.cmake
cmake_minimum_required(VERSION 3.28)
include(${SRC}/tools/lv2/lv2prog.cmake)
file(MAKE_DIRECTORY ${OUT})
xspe_lv2_nums(input ${SRC})
xspe_lv2_generate(${OUT}/lv2nums.h "${CTIL}" "${CTIL_OPTS}" ${SRC} "" "" "${input}")
set(compile ${CC} ${XSPE_LV2_CFLAGS} -std=c99 -O2 -Wall -Wextra -Werror -I${SRC}/tools/ctil/resolute/lv2 -I${OUT}
    -c ${CMAKE_CURRENT_LIST_DIR}/count.c -o ${OUT}/count.o)
execute_process(COMMAND ${compile} RESULT_VARIABLE rc ERROR_VARIABLE err)
if(NOT rc EQUAL 0)
    message(FATAL_ERROR "the call with its own arguments does not compile (${rc}): ${err}")
endif()
execute_process(COMMAND ${compile} -DWRONG RESULT_VARIABLE rc ERROR_VARIABLE err)
if(rc EQUAL 0)
    message(FATAL_ERROR "a call of sys_fs_read with three arguments compiles, and it takes four")
elseif(NOT err MATCHES "sys_fs_read takes another number of arguments")
    message(FATAL_ERROR "the call with three arguments is refused for another reason: ${err}")
endif()
# a word of guest memory is a memcpy of 4 bytes: a load in a program for LV2, never a call
file(WRITE ${OUT}/word.c "#include <stdint.h>\n#include <string.h>\nuint32_t word(const void *p) { uint32_t v; memcpy(&v, p, 4); return v; }\n")
execute_process(COMMAND ${CC} ${XSPE_LV2_CFLAGS} -std=c99 -O2 -isystem ${SRC}/tools/ctil/resolute/common/inc -S ${OUT}/word.c -o -
    RESULT_VARIABLE rc OUTPUT_VARIABLE asm ERROR_VARIABLE err)
if(NOT rc EQUAL 0 OR NOT asm MATCHES "lwz")
    message(FATAL_ERROR "a word that memcpy takes does not compile (${rc}): ${err}${asm}")
elseif(asm MATCHES "bl memcpy")
    message(FATAL_ERROR "a word of memory is a call of memcpy: XSPE_LV2_CFLAGS take from the compiler what it knows of it:\n${asm}")
endif()
set(rt ${SRC}/tools/ctil/resolute)
file(WRITE ${OUT}/lv2parts.h "#define CTIL_LV2_PARTS {0u,1u}\n#define CTIL_LV2_CODE_MIB 16\n")
file(GLOB host ${rt}/lv2/*.c ${rt}/window/*lv2*.c)
foreach(f ${host})
    execute_process(COMMAND ${CC} ${XSPE_LV2_CFLAGS} -std=c99 -O2 -Wall -Wextra -Werror -DCTIL_PREFIX=kit
            "-DCTIL_ENV_PREFIX=\"KIT_\"" -DCTIL_ONE_THREAD -DCTIL_WINDOW_LV2 -DCTIL_WINDOW_NO_VULKAN -DCTIL_AUDIO_LV2_AUDIO
            -DCTIL_MEM_WINDOW=0x100000u -fno-builtin -I${rt}/lv2 -I${rt}/common -I${rt}/unix -isystem ${rt}/common/inc
            -I${OUT} -fsyntax-only ${f}
        RESULT_VARIABLE rc ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${f} does not compile for LV2 (${rc}): ${err}")
    endif()
endforeach()
