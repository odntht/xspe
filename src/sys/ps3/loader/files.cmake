# SPDX-License-Identifier: GPL-3.0-or-later
# The PS3 loader, in load order (after src/lib).
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/hosts.lisp
    ${CMAKE_CURRENT_LIST_DIR}/util.lisp
    ${CMAKE_CURRENT_LIST_DIR}/keys.lisp
    ${CMAKE_CURRENT_LIST_DIR}/self.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pup.lisp
    ${CMAKE_CURRENT_LIST_DIR}/edat.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rtti.lisp
    ${CMAKE_CURRENT_LIST_DIR}/elf.lisp
    ${CMAKE_CURRENT_LIST_DIR}/prx.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pkg.lisp
    ${CMAKE_CURRENT_LIST_DIR}/disc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/boot.lisp)
