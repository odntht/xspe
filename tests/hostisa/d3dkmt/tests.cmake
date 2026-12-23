# SPDX-License-Identifier: GPL-3.0-or-later
set(d3dkmt_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(d3dkmt_kmd ${XSPE_CORE} ${XSPE_HOSTISA_D3DKMT_NV} ${d3dkmt_t}/kmd.lisp)
add_test(NAME d3dkmt_kmd_layout
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/d3dkmt_kmd_layout.rsp ${XSPE_CC_ARG}
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_D3DKMT_NV};${d3dkmt_t}/kmdlayout.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/d3dkmt_kmd_layout -P ${d3dkmt_t}/kmdlayout.cmake)
add_test(NAME d3dkmt_nv_probe
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/d3dkmt_nv_probe.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_D3DKMT_NV};${d3dkmt_t}/probe.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/d3dkmt_nv_probe -P ${d3dkmt_t}/probe.cmake)
set_tests_properties(d3dkmt_nv_probe PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
xspe_eval_test(isel_hostisa_d3dkmt ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${XSPE_ISEL_HOSTISA}
    ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/d3dkmt_nv.lisp ${d3dkmt_t}/hostisa.lisp)
xspe_eval_test(d3dkmt_nv_present ${XSPE_CORE} ${XSPE_HOSTISA_D3DKMT_NV}
    ${XSPE_PRESENT_D3DKMT_NV} ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp
    ${d3dkmt_t}/present.lisp)
# the calls that a raw presenter stands on (src/core/gfx/gpucard.lisp), the same steps on both systems
xspe_eval_test(d3dkmt_nv_card ${XSPE_CORE} ${XSPE_HOSTISA_D3DKMT_NV} ${PROJECT_SOURCE_DIR}/src/core/gfx/gpucard.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/d3dkmt/card.lisp ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/card.lisp ${d3dkmt_t}/card.lisp)
# every word that the presenter hands to the card, the same operations on both systems
xspe_eval_test(d3dkmt_nv_present_words ${XSPE_CORE} ${XSPE_HOSTISA_D3DKMT_NV}
    ${XSPE_PRESENT_D3DKMT_NV} ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp
    ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/nvwords.lisp ${d3dkmt_t}/present_words.lisp)
xspe_eval_test(d3dkmt_nv_present_grv ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp ${grvnv_plans} ${XSPE_HOSTISA_D3DKMT_NV}
    ${XSPE_PRESENT_D3DKMT_NV} ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp
    ${d3dkmt_t}/present_grv.lisp)
add_test(NAME d3dkmt_nv_present_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/d3dkmt_nv_probe.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_D3DKMT_NV};${XSPE_PRESENT_D3DKMT_NV};${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp;${d3dkmt_t}/present_hw.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/d3dkmt_nv_present_hw -P ${d3dkmt_t}/present_hw.cmake)
set_tests_properties(d3dkmt_nv_present_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
add_test(NAME d3dkmt_nv_grv_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/d3dkmt_nv_probe.rsp
        -DCTIL_GEN_OPTS=@${xspe_ctil_optdir}/sm89_grv.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DGEN_INPUT=${XSPE_CORE};${XSPE_NVSASS_SM89};${XSPE_ISEL_CORE};${XSPE_ISEL_SM89};${XSPE_ISEL_GRV};${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp;${grvnv_plans};${d3dkmt_t}/grv_hw_gen.lisp"
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_D3DKMT_NV}" -DRUNNER=${d3dkmt_t}/grv_hw.lisp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/d3dkmt_nv_grv_hw -P ${d3dkmt_t}/grv_hw.cmake)
set_tests_properties(d3dkmt_nv_grv_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
add_test(NAME d3dkmt_nv_present_grv_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/d3dkmt_nv_probe.rsp
        -DCTIL_GEN_OPTS=@${xspe_ctil_optdir}/sm89_grv.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DGEN_INPUT=${XSPE_CORE};${XSPE_NVSASS_SM89};${XSPE_ISEL_CORE};${XSPE_ISEL_SM89};${XSPE_ISEL_GRV};${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp;${grvnv_plans};${d3dkmt_t}/present_grv_hw_gen.lisp"
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_D3DKMT_NV};${XSPE_PRESENT_D3DKMT_NV};${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp"
        -DRUNNER=${d3dkmt_t}/present_grv_hw.lisp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/d3dkmt_nv_present_grv_hw -P ${d3dkmt_t}/present_grv_hw.cmake)
set_tests_properties(d3dkmt_nv_present_grv_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
