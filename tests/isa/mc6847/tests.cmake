# SPDX-License-Identifier: GPL-3.0-or-later
# The MC6847's pixel (src/isa/mc6847/pixel.lisp) against the CoCo's and the MC-10's: some lines of 24 random states
# evaluated, the whole pictures of 128 lowered. The graph's function is made here, with the search (cmake/pixelnodes.lisp).
set(mc6847_t ${CMAKE_CURRENT_LIST_DIR})
set(mc6847_judge ${XSPE_CORE} ${XSPE_MC6847} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV} ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp
    ${PROJECT_SOURCE_DIR}/tests/grv/judge.lisp ${XSPE_PIXEL_SEARCH}
    ${PROJECT_SOURCE_DIR}/src/lib/package.lisp
    ${PROJECT_SOURCE_DIR}/src/dev/io/m6821/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/io/m6821/m6821.lisp
    ${XSPE_M6809} ${PROJECT_SOURCE_DIR}/src/sys/coco/package.lisp ${PROJECT_SOURCE_DIR}/src/sys/coco/sched.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/coco/vdg.lisp
    ${XSPE_M6800} ${PROJECT_SOURCE_DIR}/src/sys/mc10/package.lisp ${PROJECT_SOURCE_DIR}/src/sys/mc10/sched.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/mc10/vdg.lisp)
xspe_eval_test(mc6847_pixel ${mc6847_judge} ${mc6847_t}/few.lisp ${mc6847_t}/pixel.lisp ${PROJECT_SOURCE_DIR}/tests/grv/run.lisp)
xspe_lower_test(mc6847_pixel ${mc6847_judge} ${mc6847_t}/all.lisp ${mc6847_t}/pixel.lisp)
# the picture made by the software GPU host (src/present/swgrvraster.lisp) from those rules, all 32 sets of pins
xspe_eval_test(mc6847_sw ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MC6847} ${XSPE_ISEL_CORE} ${XSPE_ISEL_GRV}
    ${PROJECT_SOURCE_DIR}/src/isel/grvrun.lisp ${XSPE_PRESENT_SW} ${PROJECT_SOURCE_DIR}/src/present/sxgrv.lisp
    ${PROJECT_SOURCE_DIR}/src/present/swgrvraster.lisp ${XSPE_PIXEL_SEARCH}
    ${PROJECT_SOURCE_DIR}/src/present/pixelpicture.lisp ${mc6847_t}/small.lisp ${mc6847_t}/device.lisp
    ${mc6847_t}/devicerun.lisp)
# the picture made by the build's own GPU host from those rules (src/present/pixelpicture.lisp), all 32 sets of pins, on
# the real device against the instructions run here; a validation layer's message fails it
if(XSPE_PRESENT_VK AND XSPE_VULKAN_INCLUDE AND XSPE_VULKAN_LIB)
    set(mc6847_device ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MC6847} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${XSPE_ISEL_CORE}
        ${XSPE_PIXEL_SEARCH} ${PROJECT_SOURCE_DIR}/src/present/pixelpicture.lisp ${mc6847_t}/large.lisp ${mc6847_t}/device.lisp)
    list(REMOVE_DUPLICATES mc6847_device)
    add_test(NAME mc6847_device
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/mc6847_device.rsp -DPREFIX=${XSPE_PREFIX} ${XSPE_CC_ARG}
            -DRT=${PROJECT_SOURCE_DIR}/tools/ctil/resolute -DVKINC=${XSPE_VULKAN_INCLUDE} -DVKLIB=${XSPE_VULKAN_LIB}
            "-DINPUT=${mc6847_device}" -DEXPECTED=${mc6847_t}/device.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/mc6847_device
            -DVALIDATE=ON -DACCEPT=${XSPE_ACCEPT} -P ${PROJECT_SOURCE_DIR}/tests/present/gpu.cmake)
    set_tests_properties(mc6847_device PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE)
endif()
