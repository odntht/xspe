# SPDX-License-Identifier: GPL-3.0-or-later
# GCN (gfx7, the PS4's Liverpool): the formats, opcodes and semantics from AMD's guide (gen/, tools/gcngen), the decoder.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/defgcn.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/enc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/unread.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gen/sem.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fpmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/decode.lisp)
# its pairs' family (src/isel/files.cmake): GCN's and RDNA's onto SPIR-V share src/isel/amdspv.lisp and amdspvt.lisp
set(XSPE_ISEL_GUEST_FAMILY_gcn amd)
