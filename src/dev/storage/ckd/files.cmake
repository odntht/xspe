# SPDX-License-Identifier: GPL-3.0-or-later
# A count-key-data DASD control unit and its disks (tab.lisp: the devices' and
# control units' tables and the data buffer; ckd.lisp: the units, their tracks
# and sense; ccw.lisp: the channel commands), over Hercules CKD images as media
# of src/dev/storage/blk (a machine lists dev/dev and dev/storage/blk before
# it). The S/370 machine's channel (src/sys/s390) calls it.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/tab.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ckd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ccw.lisp)
