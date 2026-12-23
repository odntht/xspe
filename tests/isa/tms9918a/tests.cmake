# SPDX-License-Identifier: GPL-3.0-or-later
# The TMS9918A's lines and a pixel's instructions (src/dev/video/tms9918, src/isa/tms9918a) against the text that drew them
# before: 2 random pictures evaluated, 96 lowered. The graph's function is made here, with the search.
set(tms9918a_t ${CMAKE_CURRENT_LIST_DIR})
set(tms9918a_dev ${PROJECT_SOURCE_DIR}/src/dev/video/tms9918)
set(tms9918a_judge ${XSPE_CORE} ${XSPE_LIB} ${XSPE_TMS9918A} ${tms9918a_dev}/package.lisp ${tms9918a_dev}/tms9918.lisp
    ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp
    ${XSPE_PIXEL_SEARCH} ${tms9918a_t}/before.lisp)
xspe_eval_test(tms9918a_pixel ${tms9918a_judge} ${tms9918a_t}/few.lisp ${tms9918a_t}/pixel.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(tms9918a_pixel ${tms9918a_judge} ${tms9918a_t}/all.lisp ${tms9918a_t}/pixel.lisp)
xspe_eval_test(tms9918a_rules ${XSPE_CORE} ${XSPE_LIB} ${XSPE_TMS9918A} ${tms9918a_dev}/package.lisp ${tms9918a_dev}/tms9918.lisp ${tms9918a_t}/rules.lisp)
