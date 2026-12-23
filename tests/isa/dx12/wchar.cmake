# SPDX-License-Identifier: GPL-3.0-or-later
# WCHAR (wchar_t) is 2 bytes on Windows and 4 bytes under DirectX-Headers'
# wsl/winadapter.h on LP64 POSIX hosts (FreeBSD, Linux, macOS).
#   cmake -DCTIL=... -DCORE="files" -DLISP="files" -DWCHAR=... -DOUT=dir -P wchar.cmake
cmake_minimum_required(VERSION 3.28)
# ctil's options from the test (-DCTIL_OPTS=@<file>, tests/CMakeLists.txt): ctil reads no environment variable
if(CTIL_OPTS)
    list(APPEND CTIL ${CTIL_OPTS})
endif()
include(${CMAKE_CURRENT_LIST_DIR}/../../caches.cmake)
file(MAKE_DIRECTORY "${OUT}")
set(failed "")
foreach(case
        "win32|2 288 256"
        "unix|4 544 512")
    string(REPLACE "|" ";" parts "${case}")
    list(GET parts 0 os)
    list(GET parts 1 want)
    set(model "${OUT}/build_${os}.lisp")
    file(WRITE "${model}" "(in-package :core)\n(defmodel build :family build :role :build :os :${os})\n")
    execute_process(COMMAND ${CTIL} --eval ${ctil_cache_args} ${CORE} "${model}" ${LISP} ${WCHAR}
        OUTPUT_VARIABLE out ERROR_VARIABLE err RESULT_VARIABLE rc)
    string(STRIP "${out}" out)
    if(NOT rc EQUAL 0 OR NOT out STREQUAL "${want}")
        string(APPEND failed "\n  ${os}: exit ${rc}, got [${out}] (wanted [${want}]), stderr [${err}]")
    endif()
    message("${os}: ${out}")
endforeach()
if(failed)
    message(FATAL_ERROR "Direct3D 12 WCHAR layout mismatch:${failed}")
endif()
