# SPDX-License-Identifier: GPL-3.0-or-later
# Texas Instruments TI-99/4A (src/sys/ti99), in a build of it (XSPE_MACHINE=ti99).
if(XSPE_MACHINE STREQUAL "ti99")
    set(ti99_t ${CMAKE_CURRENT_LIST_DIR})
    set(ti99_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_TMS9900} ${XSPE_TMS9918A} ${XSPE_TMS9918} ${XSPE_SN76489} ${XSPE_TMS5220} ${XSPE_TI99})
    xspe_eval_test(ti99_dev ${ti99_lisp} ${ti99_t}/dev.lisp)
    xspe_eval_test(ti99_low ${ti99_lisp} ${ti99_t}/low.lisp ${ti99_t}/run.lisp)
    xspe_lower_test(ti99_low ${ti99_lisp} ${ti99_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "ti99" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(ti99_out ${CMAKE_CURRENT_BINARY_DIR}/ti99)
        add_test(NAME ti99_mkrom
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkrom.py ${ti99_out}/test.ti99)
        set_tests_properties(ti99_mkrom PROPERTIES FIXTURES_SETUP ti99_mkrom)
        add_test(NAME ti99_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x8380 ${ti99_out}/test.ti99)
        set_tests_properties(ti99_kit PROPERTIES FIXTURES_REQUIRED ti99_mkrom
            PASS_REGULAR_EXPRESSION "frame 2 hash B8735613C0EBA125 size 256x192.*peek 00008380 994A0002")
    endif()
endif()
