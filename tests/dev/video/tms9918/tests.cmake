# SPDX-License-Identifier: GPL-3.0-or-later
# Texas Instruments TMS9918A VDP (src/dev/video/tms9918), in a build whose machine loads it (msx1, coleco).
if(XSPE_TMS9918)
    xspe_eval_test(dev_tms9918 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_TMS9918A} ${XSPE_TMS9918} ${CMAKE_CURRENT_LIST_DIR}/tms9918.lisp)
endif()
