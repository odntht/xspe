# SPDX-License-Identifier: GPL-3.0-or-later
set(nvrm_t ${CMAKE_CURRENT_LIST_DIR})
xspe_eval_test(nvrm_kmd ${XSPE_CORE} ${XSPE_HOSTISA_NVRM} ${nvrm_t}/kmd.lisp)
# the presenter's Pascal kernels: gen/sm61k.lisp is what sm61k.lisp's instructions assemble to
add_test(NAME nvrm_sm61k_gen
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_sm61k_gen.rsp
        "-DINPUT=${XSPE_CORE};${XSPE_NVSASS_SM61};${PROJECT_SOURCE_DIR}/src/hostisa/nvrm/sm61k.lisp" -DACCEPT=${XSPE_ACCEPT}
        -DGEN=${PROJECT_SOURCE_DIR}/src/hostisa/nvrm/gen/sm61k.lisp -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_sm61k.lisp
        -P ${nvrm_t}/sm61kgen.cmake)
add_test(NAME nvrm_kmd_layout
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_kmd_layout.rsp ${XSPE_CC_ARG}
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvrm_t}/kmdlayout.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_kmd_layout -P ${nvrm_t}/kmdlayout.cmake)
add_test(NAME nvrm_probe
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_probe.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvrm_t}/probe.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_probe -P ${nvrm_t}/probe.cmake)
set_tests_properties(nvrm_probe PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
add_test(NAME nvrm_sm61_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_sm61_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvrm_t}/sm61_hw.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_sm61_hw -P ${nvrm_t}/sm61_hw.cmake)
set_tests_properties(nvrm_sm61_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# one clear by the 3D class on the card (cls3d.lisp), every pixel compared
add_test(NAME nvrm_clear3d_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_clear3d_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvrm_t}/clear3d.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_clear3d_hw -P ${nvrm_t}/clear3d.cmake)
set_tests_properties(nvrm_clear3d_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# blending by the 3D class on a Pascal card: what the alpha gets with "separate alpha" off
add_test(NAME nvrm_blend3d_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_blend3d_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DNAME=nvrm_blend3d_hw
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvrm_t}/draw3d.lisp;${nvrm_t}/blend3d.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_blend3d_hw -P ${nvrm_t}/draw3d.cmake)
set_tests_properties(nvrm_blend3d_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# the rasterizer, the viewport and the scissor of a graphics state, as the clauses of state3d.lisp send them
add_test(NAME nvrm_raster3d_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_raster3d_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DNAME=nvrm_raster3d_hw
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${PROJECT_SOURCE_DIR}/src/dev/gpu/nvgpu/state3d.lisp;${nvrm_t}/draw3d.lisp;${nvrm_t}/raster3d.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_raster3d_hw -P ${nvrm_t}/draw3d.cmake)
set_tests_properties(nvrm_raster3d_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# the vertex input of a graphics state (input3d.lisp): every vertex format, the streams' ends, the index buffer
set(nvgpu_s ${PROJECT_SOURCE_DIR}/src/dev/gpu/nvgpu)
add_test(NAME nvrm_input3d_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_input3d_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DNAME=nvrm_input3d_hw
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvgpu_s}/fmtname.lisp;${nvgpu_s}/input3d.lisp;${nvrm_t}/draw3d.lisp;${nvrm_t}/input3d.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_input3d_hw -P ${nvrm_t}/draw3d.cmake)
set_tests_properties(nvrm_input3d_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# whole states one after another: nothing of a draw is left for the next (after3d.lisp)
add_test(NAME nvrm_after3d_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_after3d_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DNAME=nvrm_after3d_hw
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${nvgpu_s}/fmtname.lisp;${nvgpu_s}/state3d.lisp;${nvgpu_s}/input3d.lisp;${nvrm_t}/draw3d.lisp;${nvrm_t}/after3d.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_after3d_hw -P ${nvrm_t}/draw3d.cmake)
set_tests_properties(nvrm_after3d_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# a Switch's draws by the card, with the guest's own programs, and by the processor (nxcard3d.lisp): one picture
set(nvrm_nxcard ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B} ${XSPE_NVSASS_SM53}
    ${XSPE_PRESENT_SW} ${PROJECT_SOURCE_DIR}/src/sys/nx/swshow.lisp ${PROJECT_SOURCE_DIR}/src/sys/nx/raster.lisp ${XSPE_HOSTISA_NVRM}
    ${nvgpu_s}/fmtname.lisp ${nvgpu_s}/state3d.lisp ${nvgpu_s}/input3d.lisp ${nvrm_t}/draw3d.lisp ${nvrm_t}/nxcard3d.lisp)
list(REMOVE_DUPLICATES nvrm_nxcard)
add_test(NAME nvrm_nxcard3d_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_nxcard3d_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DNAME=nvrm_nxcard3d_hw -DSCREEN=1 "-DINPUT=${nvrm_nxcard}"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_nxcard3d_hw -P ${nvrm_t}/draw3d.cmake)
set_tests_properties(nvrm_nxcard3d_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
set(nvrm_gen ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp ${grvnv_plans} ${nvrm_t}/grvgen.lisp)
add_test(NAME nvrm_exec_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
        -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_exec_hw.rsp
        -DCTIL_GEN_OPTS=@${xspe_ctil_optdir}/sm89_grv.rsp
        ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DGEN_INPUT=${XSPE_CORE};${XSPE_NVSASS_SM89};${nvrm_gen};${nvrm_t}/exec_hw_gen.lisp"
        "-DGEN61_INPUT=${XSPE_CORE};${XSPE_NVSASS_SM61};${nvrm_gen};${nvrm_t}/exec_hw_gen.lisp"
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM}" -DRUNNER=${nvrm_t}/exec_hw.lisp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_exec_hw -P ${nvrm_t}/exec_hw.cmake)
set_tests_properties(nvrm_exec_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
xspe_eval_test(isel_hostisa_nvrm ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isel/package.lisp ${XSPE_ISEL_GRV} ${XSPE_ISEL_HOSTISA}
    ${PROJECT_SOURCE_DIR}/src/hostisa/gpu/nvrm.lisp ${nvrm_t}/hostisa.lisp)
# Pascal's launches run on the ISA's executor (sm61ref.lisp)
xspe_eval_test(nvrm_present ${XSPE_CORE} ${XSPE_NVSASS_SM61} ${XSPE_HOSTISA_NVRM} ${XSPE_HOSTISA_NVRM_SM61REF}
    ${XSPE_PRESENT_NVRM} ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp
    ${nvrm_t}/present.lisp)
# the calls that a raw presenter stands on (src/core/gfx/gpucard.lisp), the same steps on both systems
xspe_eval_test(nvrm_card ${XSPE_CORE} ${XSPE_HOSTISA_NVRM} ${PROJECT_SOURCE_DIR}/src/core/gfx/gpucard.lisp
    ${PROJECT_SOURCE_DIR}/src/hostisa/nvrm/card.lisp ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/card.lisp ${nvrm_t}/card.lisp)
# a constant number of a card that the build has not stops it
add_test(NAME nvrm_card_err
    COMMAND $<TARGET_FILE:ctil> @${xspe_ctil_optdir}/nvrm_card_err.rsp --eval ${xspe_ctil_cache_args} ${XSPE_CORE} ${XSPE_HOSTISA_NVRM}
        ${PROJECT_SOURCE_DIR}/src/core/gfx/gpucard.lisp ${PROJECT_SOURCE_DIR}/src/hostisa/nvrm/card.lisp ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/carderr.lisp)
set_tests_properties(nvrm_card_err PROPERTIES WILL_FAIL FALSE
    PASS_REGULAR_EXPRESSION "gpucard: BLOCK-WRITE32 of card 1, which this build has not")
add_test(NAME nvrm_card_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_card_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${PROJECT_SOURCE_DIR}/src/core/gfx/gpucard.lisp;${PROJECT_SOURCE_DIR}/src/hostisa/nvrm/card.lisp;${nvrm_t}/card_hw.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_card_hw -P ${nvrm_t}/card_hw.cmake)
set_tests_properties(nvrm_card_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
# every word that the presenter hands to the card, the same operations on both systems
xspe_eval_test(nvrm_present_words ${XSPE_CORE} ${XSPE_NVSASS_SM61} ${XSPE_HOSTISA_NVRM} ${XSPE_HOSTISA_NVRM_SM61REF}
    ${XSPE_PRESENT_NVRM} ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp
    ${PROJECT_SOURCE_DIR}/tests/hostisa/gpu/nvwords.lisp ${nvrm_t}/present_words.lisp)
# a machine's draws are the CPU's, with the card and without it: present_sw_draw's pictures, pixel for pixel
xspe_eval_test(nvrm_present_draw ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/src/isa/rsx/package.lisp
    ${PROJECT_SOURCE_DIR}/src/isa/rsx/format.lisp ${XSPE_HOSTISA_NVRM} ${XSPE_PRESENT_NVRM}
    ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp ${PROJECT_SOURCE_DIR}/tests/present/swdraw.lisp
    ${nvrm_t}/present_draw.lisp)
xspe_eval_test(nvrm_present_grv ${XSPE_CORE} ${XSPE_NVSASS_SM89} ${XSPE_ISEL_CORE} ${XSPE_ISEL_SM89} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvnv.lisp ${grvnv_plans} ${XSPE_HOSTISA_NVRM}
    ${XSPE_PRESENT_NVRM} ${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp
    ${nvrm_t}/present_grv.lisp)
add_test(NAME nvrm_present_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
        -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_present_hw.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${XSPE_PRESENT_NVRM};${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp;${nvrm_t}/present_hw.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_present_hw -P ${nvrm_t}/present_hw.cmake)
set_tests_properties(nvrm_present_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
add_test(NAME nvrm_present_grv_hw
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches}
        -DCTIL_OPTS=@${xspe_ctil_optdir}/nvrm_present_grv_hw.rsp
        -DCTIL_GEN_OPTS=@${xspe_ctil_optdir}/sm89_grv.rsp ${XSPE_CC_ARG} -DPREFIX=${XSPE_PREFIX}
        -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute
        "-DGEN_INPUT=${XSPE_CORE};${XSPE_NVSASS_SM89};${nvrm_gen};${nvrm_t}/present_grv_hw_gen.lisp"
        "-DGEN61_INPUT=${XSPE_CORE};${XSPE_NVSASS_SM61};${nvrm_gen};${nvrm_t}/present_grv_hw_gen.lisp"
        "-DINPUT=${XSPE_CORE};${XSPE_HOSTISA_NVRM};${XSPE_PRESENT_NVRM};${PROJECT_SOURCE_DIR}/src/core/gfx/noraster.lisp"
        -DRUNNER=${nvrm_t}/present_grv_hw.lisp
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/nvrm_present_grv_hw -P ${nvrm_t}/present_grv_hw.cmake)
set_tests_properties(nvrm_present_grv_hw PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
if(UNIX AND CMAKE_SYSTEM_NAME STREQUAL "Linux")
    # Concurrent threads on the nvrm resolute's argument block, errno and map table (#4235).
    add_executable(nvrm_threads ${nvrm_t}/threads.c ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/nvrm/nvrm.c)
    target_compile_definitions(nvrm_threads PRIVATE CTIL_PREFIX=nvrmt)
    target_include_directories(nvrm_threads PRIVATE
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/nvrm
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/unix
        ${PROJECT_SOURCE_DIR}/tools/ctil/resolute/common)
    target_link_libraries(nvrm_threads PRIVATE Threads::Threads)
    if(CMAKE_C_COMPILER_ID MATCHES "Clang|GNU")
        target_compile_options(nvrm_threads PRIVATE -std=c99 -O2 -Wall -Wextra -Werror)
    endif()
    add_test(NAME nvrm_threads COMMAND nvrm_threads)
    set_tests_properties(nvrm_threads PROPERTIES TIMEOUT 60 PROCESSORS 6)
endif()
