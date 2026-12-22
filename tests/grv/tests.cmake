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
# the same on RDNA (onrdna.lisp): each graph lowered by src/isel/grvrdna.lisp with the build's plans of it and run by the
# executor of src/isa/rdna; what it refuses is said, and the undefined shift that GRVRUN reads as 0 is seen to differ
if(rdna_grvplans)
    set(grv_rdna ${XSPE_CORE} ${XSPE_RDNA_GFX1036} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${grv_judge}
        ${PROJECT_SOURCE_DIR}/src/isel/rdnaforms.lisp ${PROJECT_SOURCE_DIR}/src/isel/grvrdna.lisp ${rdna_grvplans}
        ${grv_t}/onrdna.lisp)
    xspe_eval_test(grv_judge_rdna ${grv_rdna} ${grv_t}/faults.lisp ${grv_t}/run.lisp)
    xspe_lower_test(grv_judge_rdna ${grv_rdna} ${grv_t}/faults.lisp)
endif()
