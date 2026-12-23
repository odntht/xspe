# SPDX-License-Identifier: GPL-3.0-or-later
# The BCM4318 wireless card (src/dev/net/wlan) by its IO function: dev_wlan evaluates wlan.lisp, lower_dev_wlan lowers it and runs
# it. Both print the same.
set(xspe_wlan_saved ${XSPE_LISP})
set(XSPE_LISP)
foreach(area dev/dev dev/net/wlan)
    include(${PROJECT_SOURCE_DIR}/src/${area}/files.cmake)
endforeach()
set(xspe_wlan_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_wlan_saved})
set(dev_wlan ${XSPE_CORE} ${XSPE_LIB} ${xspe_wlan_files} ${CMAKE_CURRENT_LIST_DIR}/wlan.lisp)
xspe_eval_test(dev_wlan ${dev_wlan} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_dev_wlan dev_wlan ${dev_wlan})
