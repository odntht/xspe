# SPDX-License-Identifier: GPL-3.0-or-later
# The System/370's own files (src/sys/s390) in every build: its cards (s390_cards), its 3705 statements and its wait
# (s390_ncp).
set(xspe_s390_saved ${XSPE_LISP})
set(xspe_s390_bus_saved ${XSPE_S390_BUS})
set(XSPE_LISP)
set(XSPE_S390_BUS ON)
xspe_s390_files(s390_machine_isa "s370")
include(${PROJECT_SOURCE_DIR}/src/dev/dev/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/storage/blk/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/storage/ckd/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/bus/css/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/net/c3705/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/sys/s390/files.cmake)
set(s390_machine_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_s390_saved})
set(XSPE_S390_BUS ${xspe_s390_bus_saved})
# a deck read and punched again by channel programs, in code page 037 and in 1047; evaluated over the reference store
# of src/lib/hosts.lisp and lowered over real files in its folder (both print the same)
set(s390_cards ${XSPE_CORE} ${XSPE_LIB} ${s390_machine_isa} ${s390_machine_files} ${CMAKE_CURRENT_LIST_DIR}/cards.lisp)
xspe_eval_test(s390_cards ${s390_cards} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_s390_cards s390_cards ${s390_cards})
# who may connect to a 3705 by its statement, and a waiting CPU that ends its slice in time
set(s390_ncp ${XSPE_CORE} ${XSPE_LIB} ${s390_machine_isa} ${s390_machine_files} ${CMAKE_CURRENT_LIST_DIR}/ncp.lisp)
xspe_eval_test(s390_ncp ${s390_ncp} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_s390_ncp s390_ncp ${s390_ncp})
