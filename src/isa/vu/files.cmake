# SPDX-License-Identifier: GPL-3.0-or-later
# The PS2's vector units in micro mode and the VIF (src/isa/vu/README.md).
# The arithmetic is the EE's (src/isa/mips/eefloat.lisp): a build or test
# that loads this ISA loads ISA.MIPS first.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/state.lisp
    ${CMAKE_CURRENT_LIST_DIR}/micro.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fpmode.lisp
    ${CMAKE_CURRENT_LIST_DIR}/window.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vif.lisp)
