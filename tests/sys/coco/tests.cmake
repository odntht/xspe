# SPDX-License-Identifier: GPL-3.0-or-later
# TRS-80 Color Computer (src/sys/coco), in a build of it (XSPE_MACHINE=coco).
if(XSPE_MACHINE STREQUAL "coco")
    set(coco_t ${CMAKE_CURRENT_LIST_DIR})
    set(coco_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M6809} ${XSPE_M6821} ${XSPE_MC6847} ${XSPE_COCO})
    xspe_eval_test(coco_dev ${coco_lisp} ${coco_t}/dev.lisp)
    xspe_eval_test(coco_low ${coco_lisp} ${coco_t}/low.lisp ${coco_t}/run.lisp)
    xspe_lower_test(coco_low ${coco_lisp} ${coco_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "coco" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(coco_out ${CMAKE_CURRENT_BINARY_DIR}/coco)
        add_test(NAME coco_mkbin
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkbin.py ${coco_out}/test.bin)
        set_tests_properties(coco_mkbin PROPERTIES FIXTURES_SETUP coco_mkbin)
        add_test(NAME coco_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x0300 ${coco_out}/test.bin)
        set_tests_properties(coco_kit PROPERTIES FIXTURES_REQUIRED coco_mkbin
            PASS_REGULAR_EXPRESSION "frame 2 hash 84132941D8F27405 size 256x192.*peek 00000300 C0020000")
    endif()
endif()
