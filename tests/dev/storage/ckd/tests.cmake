# SPDX-License-Identifier: GPL-3.0-or-later
# The CKD DASD (src/dev/storage/ckd) over Hercules CKD images (src/lib/cckd.lisp) that the test makes itself.
# dev_ckd evaluates ckd.lisp over the reference store of src/lib/hosts.lisp; lower_dev_ckd lowers it and runs it
# over real files in its folder. Both print the same.
set(xspe_ckd_saved ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/dev/dev/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/storage/blk/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/storage/ckd/files.cmake)
set(xspe_ckd_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_ckd_saved})
set(dev_ckd ${XSPE_CORE} ${XSPE_LIB} ${xspe_ckd_files} ${CMAKE_CURRENT_LIST_DIR}/ckd.lisp)
xspe_eval_test(dev_ckd ${dev_ckd} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_dev_ckd dev_ckd ${dev_ckd})
