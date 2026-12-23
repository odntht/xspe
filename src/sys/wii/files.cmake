# SPDX-License-Identifier: GPL-3.0-or-later
# The Wii's own files (src/sys/wii/README.md), after the GameCube's shared hardware (src/sys/gc, its
# machine.cmake's XSPE_MACHINE_BASE): Hollywood registers, IPC and minimal synchronous IOS HLE, plus
# Broadway's high-BAT and low-memory boot setup (hollywood.lisp), which define again the hooks left in
# src/sys/gc.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/title.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ios_fs.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ios_es.lisp
    ${CMAKE_CURRENT_LIST_DIR}/es_titles.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ios_bt.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ios_crypto.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ios_net.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ios_sdio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/flash.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hollywood.lisp)
