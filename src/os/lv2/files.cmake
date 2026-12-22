# SPDX-License-Identifier: GPL-3.0-or-later
# LV2's calls (README.md), for the PS3's kernel (src/sys/ps3/lv2/files.cmake includes this file); a kit on LV2 has its
# header from the same files (tools/lv2/lv2prog.cmake, xspe_lv2_nums).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../svcdef.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/svc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/struct.lisp)
