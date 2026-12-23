# SPDX-License-Identifier: GPL-3.0-or-later
# The S/370 channels (src/dev/bus/css) in every build: channel programs on a test device (dev_css).
set(xspe_css_saved ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/dev/dev/files.cmake)
include(${PROJECT_SOURCE_DIR}/src/dev/bus/css/files.cmake)
set(xspe_css_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_css_saved})
xspe_eval_test(dev_css ${XSPE_CORE} ${XSPE_LIB} ${xspe_css_files} ${CMAKE_CURRENT_LIST_DIR}/css.lisp)
