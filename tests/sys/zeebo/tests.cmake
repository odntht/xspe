# SPDX-License-Identifier: GPL-3.0-or-later
# The Zeebo machine (src/sys/zeebo), in a build of it (XSPE_MACHINE=zeebo):
# - zeebo_dev: SDRAM/VRAM/MMIO, MDP RGB565/XRGB8888 scan-out, BREW vtables and .MOD loader;
# - zeebo_low / lower_zeebo_low: ARM11 code runs BREW vtable methods + Adreno 130 MMIO and exits cleanly;
# - zeebo_kit_mod / zeebo_kit_elf: runs generated BREW .MOD and ARM ELF32 through kit.zeebo.arm11.hle.
if(XSPE_MACHINE STREQUAL "zeebo")
    set(zb_t ${CMAKE_CURRENT_LIST_DIR})
    set(zb_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_SCANOUT} ${XSPE_FBPICTURE} ${XSPE_ZEEBO})
    xspe_eval_test(zeebo_dev ${zb_lisp} ${zb_t}/dev.lisp)
    xspe_eval_test(zeebo_low ${zb_lisp} ${zb_t}/low.lisp ${zb_t}/run.lisp)
    xspe_lower_test(zeebo_low ${zb_lisp} ${zb_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "zeebo" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(zb_out ${CMAKE_CURRENT_BINARY_DIR}/zeebo)
        add_test(NAME zeebo_mkimg
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkzeebo.py
                ${zb_out}/test.mod ${zb_out}/test.elf)
        set_tests_properties(zeebo_mkimg PROPERTIES FIXTURES_SETUP zeebo_mkimg)
        add_test(NAME zeebo_kit_mod
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x00200000 ${zb_out}/test.mod)
        set_tests_properties(zeebo_kit_mod PROPERTIES FIXTURES_REQUIRED zeebo_mkimg
            PASS_REGULAR_EXPRESSION "hash 82B51F8438AA5DA5 size 320x240.*peek 00200000 0100BEEF\npeek 00200004 01300000\npeek 00200008 00800000\npeek 0020000C 00000003\npeek 00200010 01F00400\npeek 00200014 5A454542")
        add_test(NAME zeebo_kit_elf
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x00200000 ${zb_out}/test.elf)
        set_tests_properties(zeebo_kit_elf PROPERTIES FIXTURES_REQUIRED zeebo_mkimg
            PASS_REGULAR_EXPRESSION "hash 82B51F8438AA5DA5 size 320x240.*peek 00200000 0100BEEF\npeek 00200004 01300000\npeek 00200008 00800000\npeek 0020000C 00000003\npeek 00200010 01F00400\npeek 00200014 5A454542")
    endif()
endif()
