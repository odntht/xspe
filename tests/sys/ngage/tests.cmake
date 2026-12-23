# SPDX-License-Identifier: GPL-3.0-or-later
# The N-Gage machine (src/sys/ngage), in a build of it (XSPE_MACHINE=ngage):
# - ngage_dev: SDRAM/VRAM/MMIO, RGB444/RGB565/XRGB8888 scan-out and Symbian SWI HLE;
# - ngage_low / lower_ngage_low: ARMv4T code calls Symbian SWIs, draws 176x208 LCD and exits cleanly;
# - ngage_kit_e32 / ngage_kit_elf: runs generated Symbian E32 (.app) and ARM ELF32 through kit.ngage.arm7tdmi.hle.
if(XSPE_MACHINE STREQUAL "ngage")
    set(ng_t ${CMAKE_CURRENT_LIST_DIR})
    set(ng_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_SCANOUT} ${XSPE_FBPICTURE} ${XSPE_NGAGE})
    xspe_eval_test(ngage_dev ${ng_lisp} ${ng_t}/dev.lisp)
    xspe_eval_test(ngage_ownmem ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/lib/win1g.lisp ${XSPE_LIB}
        ${XSPE_A32} ${XSPE_SCANOUT} ${XSPE_FBPICTURE} ${XSPE_NGAGE} ${ng_t}/ownmem.lisp)
    xspe_eval_test(ngage_low ${ng_lisp} ${ng_t}/low.lisp ${ng_t}/run.lisp)
    xspe_lower_test(ngage_low ${ng_lisp} ${ng_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "ngage" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(ng_out ${CMAKE_CURRENT_BINARY_DIR}/ngage)
        add_test(NAME ngage_mkimg
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkngage.py
                ${ng_out}/test.app ${ng_out}/test.elf)
        set_tests_properties(ngage_mkimg PROPERTIES FIXTURES_SETUP ngage_mkimg)
        add_test(NAME ngage_kit_e32
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x00100000 ${ng_out}/test.app)
        set_tests_properties(ngage_kit_e32 PROPERTIES FIXTURES_REQUIRED ngage_mkimg
            PASS_REGULAR_EXPRESSION "hash 36AAE69B74D4F213 size 176x208.*peek 00100000 101F8C19\npeek 00100004 000000B0\npeek 00100008 000000D0\npeek 0010000C 00400000\npeek 00100010 00000800\npeek 00100014 600D600D")
        add_test(NAME ngage_kit_elf
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x00100000 ${ng_out}/test.elf)
        set_tests_properties(ngage_kit_elf PROPERTIES FIXTURES_REQUIRED ngage_mkimg
            PASS_REGULAR_EXPRESSION "hash 36AAE69B74D4F213 size 176x208.*peek 00100000 101F8C19\npeek 00100004 000000B0\npeek 00100008 000000D0\npeek 0010000C 00400000\npeek 00100010 00000800\npeek 00100014 600D600D")
    endif()
endif()
