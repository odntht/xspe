# SPDX-License-Identifier: GPL-3.0-or-later
# virtio (src/dev/bus/virtio) in every build: an echo device of the test's own on modern, legacy PCI, MMIO version 1
# and 2 and CCW revisions 2 and 0, the split and packed rings in the test's guest memory, a driver that lies, and a
# device that keeps its chains over a reset.
# dev_virtio evaluates it, lower_dev_virtio lowers it and runs the program; both print the same.
set(xspe_virtio_saved ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/dev/dev/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/bus/pci/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/bus/virtio/files.cmake)
set(xspe_virtio_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_virtio_saved})
set(dev_virtio ${XSPE_CORE} ${XSPE_LIB} ${xspe_virtio_files} ${CMAKE_CURRENT_LIST_DIR}/virtio.lisp)
xspe_eval_test(dev_virtio ${dev_virtio} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_dev_virtio dev_virtio ${dev_virtio})
