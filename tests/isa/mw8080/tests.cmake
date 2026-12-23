# SPDX-License-Identifier: GPL-3.0-or-later
# A pixel of Midway's 8080 boards (src/isa/mw8080/pixel.lisp) against the text that drew it before: some lines of 24
# random pictures evaluated, 64 whole ones lowered. The graph's function is made here, with the search.
set(mw8080_t ${CMAKE_CURRENT_LIST_DIR})
set(mw8080_judge ${XSPE_CORE} ${XSPE_MW8080} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${XSPE_PIXEL_SEARCH})
xspe_eval_test(mw8080_pixel ${mw8080_judge} ${mw8080_t}/few.lisp ${mw8080_t}/pixel.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(mw8080_pixel ${mw8080_judge} ${mw8080_t}/all.lisp ${mw8080_t}/pixel.lisp)
