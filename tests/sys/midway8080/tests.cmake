# SPDX-License-Identifier: GPL-3.0-or-later
# The Midway 8080 B&W arcade board (src/sys/midway8080), in a build of it (XSPE_MACHINE=midway8080):
# - midway8080_dev: 16-bit barrel shifter, RAM/VRAM mirror, rotated 1-bpp video, DIP/inputs, watchdog;
# - midway8080_low / lower_midway8080_low: boots an 8080-subset ROM using the hardware barrel shifter,
#   handling both RST 1 (0008h) and RST 2 (0010h) IM 0 interrupts, discrete sound & watchdog, verifying
#   rotated 224x256 pixels, audio and frame hash;
# - midway8080_mkrom / midway8080_kit: runs a generated ROM in kit.midway8080.z80.hle.
if(XSPE_MACHINE STREQUAL "midway8080")
    set(mw_t ${CMAKE_CURRENT_LIST_DIR})
    set(mw_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_Z80} ${XSPE_MW8080} ${XSPE_MIDWAY8080})
    xspe_eval_test(midway8080_dev ${mw_lisp} ${mw_t}/dev.lisp)
    xspe_eval_test(midway8080_low ${mw_lisp} ${mw_t}/low.lisp ${mw_t}/run.lisp)
    xspe_lower_test(midway8080_low ${mw_lisp} ${mw_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "midway8080" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(mw_out ${CMAKE_CURRENT_BINARY_DIR}/midway8080)
        add_test(NAME midway8080_mkrom
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkrom.py ${mw_out}/test.rom)
        set_tests_properties(midway8080_mkrom PROPERTIES FIXTURES_SETUP midway8080_mkrom)
        add_test(NAME midway8080_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x2000 ${mw_out}/test.rom)
        set_tests_properties(midway8080_kit PROPERTIES FIXTURES_REQUIRED midway8080_mkrom
            PASS_REGULAR_EXPRESSION "frame 2 hash E0A95C42F1A70F25 size 224x256.*peek 00002000 5F020280")
    endif()
endif()
