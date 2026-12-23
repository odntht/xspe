# SPDX-License-Identifier: GPL-3.0-or-later
# Built-in POSIX/Linux header surface for resolute compilation (tools/xcc/src/ppdata.lisp):
# 1. Compile tests/xcc/posix_resolute.c for x86_64-sysv and aarch64-aapcs with zero -isystem paths.
# 2. Verify xcc -c compiles the real unix resolute files (unix.c on aarch64-aapcs default & CTIL_WAIT_EPOLL,
#    media.c, oss.c) cleanly with built-in headers alone (no /usr/include).
# cmake -DXCC=... -DSRC=<source tree> -DOUT=<dir> -P posix_resolute.cmake
cmake_minimum_required(VERSION 3.28)
file(REMOVE_RECURSE ${OUT})
file(MAKE_DIRECTORY ${OUT})
set(rt ${SRC}/tools/ctil/resolute)
set(bad)

foreach(tgt x86_64-sysv aarch64-aapcs)
    execute_process(COMMAND ${XCC} -t ${tgt} -c ${SRC}/tests/xcc/posix_resolute.c -o ${OUT}/pr_${tgt}.o
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0)
        string(APPEND bad "posix_resolute.c (${tgt}) failed (${rc}):\n${o}${e}\n")
    endif()
endforeach()

foreach(spec
        "unix_x64|-t x86_64-sysv|${rt}/unix/unix.c"
        "unix_a64|-t aarch64-aapcs|${rt}/unix/unix.c"
        "unix_a64_epoll|-t aarch64-aapcs -DCTIL_WAIT_EPOLL=1|${rt}/unix/unix.c"
        "media||${rt}/unix/media.c"
        "oss||${rt}/unix/oss.c")
    string(REPLACE "|" ";" parts "${spec}")
    list(GET parts 0 name)
    list(GET parts 1 flags)
    list(GET parts 2 srcfile)
    separate_arguments(flags)
    execute_process(COMMAND ${XCC} ${flags} -c -DCTIL_PREFIX=kit "-DCTIL_ENV_PREFIX=\"KIT_\""
        -I${rt}/common -I${rt}/unix ${srcfile} -o ${OUT}/${name}.o
        OUTPUT_VARIABLE o ERROR_VARIABLE e RESULT_VARIABLE rc TIMEOUT 60)
    if(NOT rc EQUAL 0)
        string(APPEND bad "resolute ${name} (${srcfile}) failed (${rc}):\n${o}${e}\n")
    endif()
endforeach()

if(bad)
    message(FATAL_ERROR "${bad}")
endif()
