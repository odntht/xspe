# SPDX-License-Identifier: GPL-3.0-or-later
# A pixel of a frame buffer (src/isa/scanout/pixel.lisp) against the text that drew the N-Gage's before: some lines of 32
# random pictures evaluated, 96 whole ones lowered. The graph's function is made here, with the search.
set(scanout_t ${CMAKE_CURRENT_LIST_DIR})
set(scanout_judge ${XSPE_CORE} ${XSPE_SCANOUT} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${XSPE_PIXEL_SEARCH})
xspe_eval_test(scanout_pixel ${scanout_judge} ${scanout_t}/few.lisp ${scanout_t}/pixel.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(scanout_pixel ${scanout_judge} ${scanout_t}/all.lisp ${scanout_t}/pixel.lisp)
