# SPDX-License-Identifier: GPL-3.0-or-later
# virtio (package.lisp): the device types and feature bits of every revision (types.lisp), the device model and
# DEFVIRTIO (virtio.lisp), the split and packed virtqueues (ring.lisp), and the transports: PCI (pci.lisp), MMIO
# (mmio.lisp) and channel I/O (ccw.lisp, not wired: README.md), with xport.lisp between them. A machine lists
# dev/dev and dev/bus/pci before it, and a virtio device's package after it.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/types.lisp
    ${CMAKE_CURRENT_LIST_DIR}/virtio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ring.lisp
    ${CMAKE_CURRENT_LIST_DIR}/pci.lisp
    ${CMAKE_CURRENT_LIST_DIR}/mmio.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ccw.lisp
    ${CMAKE_CURRENT_LIST_DIR}/xport.lisp)
