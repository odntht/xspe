# SPDX-License-Identifier: GPL-3.0-or-later
# TRS-80 MC-10 (src/sys/mc10), in a build of it (XSPE_MACHINE=mc10).
if(XSPE_MACHINE STREQUAL "mc10")
    set(mc10_t ${CMAKE_CURRENT_LIST_DIR})
    set(mc10_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M6800} ${XSPE_MC6847} ${XSPE_MC10})
    xspe_eval_test(mc10_dev ${mc10_lisp} ${mc10_t}/dev.lisp)
    xspe_eval_test(mc10_low ${mc10_lisp} ${mc10_t}/low.lisp ${mc10_t}/run.lisp)
    xspe_lower_test(mc10_low ${mc10_lisp} ${mc10_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "mc10" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(mc10_out ${CMAKE_CURRENT_BINARY_DIR}/mc10)
        add_test(NAME mc10_mkrom
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkrom.py ${mc10_out}/test.mc10)
        set_tests_properties(mc10_mkrom PROPERTIES FIXTURES_SETUP mc10_mkrom)
        add_test(NAME mc10_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x0080 ${mc10_out}/test.mc10)
        set_tests_properties(mc10_kit PROPERTIES FIXTURES_REQUIRED mc10_mkrom
            PASS_REGULAR_EXPRESSION "frame 2 hash 4F2E6693602A9C65 size 256x192.*peek 00000080 1003005B")
    endif()
endif()
