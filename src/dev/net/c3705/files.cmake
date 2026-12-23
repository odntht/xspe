# SPDX-License-Identifier: GPL-3.0-or-later
# An IBM 3705 communications controller running an NCP, on an S/370 channel
# (src/dev/net/c3705/README.md): the NCP's state and its PIUs (piu.lisp), its
# Telnet and TN3270 client (tn.lisp), its answers to VTAM (ncp.lisp) and the
# channel adapter's commands (ca.lisp). Needs src/dev/bus/css.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/piu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/tn.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ncp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ca.lisp)
