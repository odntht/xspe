# SPDX-License-Identifier: GPL-3.0-or-later
# A display controller that scans a frame buffer out of memory (fbpicture.lisp): the picture of a machine whose pixels lie
# finished in memory, each by the instructions of src/isa/scanout.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/fbpicture.lisp)
