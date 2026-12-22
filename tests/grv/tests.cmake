# SPDX-License-Identifier: GPL-3.0-or-later
# Machines' pictures judged (judge.lisp): on random states, today's pixel against the code and the graph made from the
# picture's instructions, a graph run by src/isel/grvrun.lisp; the first pixel that differs named.
set(grv_t ${CMAKE_CURRENT_LIST_DIR})
set(grv_judge ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${grv_t}/judge.lisp)
# the judge on a small machine with a fault planted in each place where it looks
xspe_eval_test(grv_judge_faults ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge}
    ${grv_t}/faults.lisp ${grv_t}/run.lisp)
xspe_lower_test(grv_judge_faults ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge}
    ${grv_t}/faults.lisp)
