# SPDX-License-Identifier: GPL-3.0-or-later
# The 3705 running an NCP (src/dev/net/c3705) on the S/370 channels (src/dev/bus/css) in every build:
# VTAM's activation of the NCP, its PU and its LU through channel programs (dev_c3705), and its client on the
# loopback network (dev_c3705_client).
set(xspe_c3705_saved ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/dev/dev/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/bus/css/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/net/c3705/files.cmake)
set(xspe_c3705_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_c3705_saved})
xspe_eval_test(dev_c3705 ${XSPE_CORE} ${XSPE_LIB} ${xspe_c3705_files} ${CMAKE_CURRENT_LIST_DIR}/c3705.lisp)
xspe_eval_test(dev_c3705_client ${XSPE_CORE} ${XSPE_LIB} ${xspe_c3705_files} ${CMAKE_CURRENT_LIST_DIR}/client.lisp)
