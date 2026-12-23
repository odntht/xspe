# SPDX-License-Identifier: GPL-3.0-or-later
# The DS's 3D engine (src/isa/ndsgx): its commands on hand-made cases whose
# values are worked out by hand in each label (ndsgx_cmd), and a frame
# through every part, evaluated and lowered, which must print the same
# counts and hash (ndsgx_frame, lower_ndsgx_frame).
set(ndsgx_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(ndsgx_cmd ${XSPE_CORE} ${XSPE_NDSGX} ${ndsgx_t}/cmd.lisp)
xspe_eval_test(ndsgx_frame ${XSPE_CORE} ${XSPE_NDSGX} ${ndsgx_t}/frame.lisp ${ndsgx_t}/run.lisp)
xspe_lower_test(ndsgx_frame ${XSPE_CORE} ${XSPE_NDSGX} ${ndsgx_t}/frame.lisp)
# a pixel's instructions (pixel.lisp) against the reference on random states: its colour, depth and attributes
set(ndsgx_judge ${XSPE_CORE} ${XSPE_NDSGX} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${ndsgx_t}/pixel.lisp)
xspe_eval_test(ndsgx_pixel ${ndsgx_judge} ${ndsgx_t}/run.lisp)
xspe_lower_test(ndsgx_pixel ${ndsgx_judge})
# the passes over the whole picture (pass.lisp) against the reference on random pictures: the rear plane, edges, fog
set(ndsgx_pass_judge ${XSPE_CORE} ${XSPE_NDSGX} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${ndsgx_t}/pass.lisp)
xspe_eval_test(ndsgx_pass ${ndsgx_pass_judge} ${ndsgx_t}/run.lisp)
xspe_lower_test(ndsgx_pass ${ndsgx_pass_judge})
# the places the reference draws at, which those instructions take for inside the picture
xspe_eval_test(ndsgx_place ${XSPE_CORE} ${XSPE_NDSGX} ${ndsgx_t}/place.lisp)
