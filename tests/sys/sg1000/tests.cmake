# SPDX-License-Identifier: GPL-3.0-or-later
# The SG-1000 machine (src/sys/sg1000), in a build of it (XSPE_MACHINE=sg1000):
# - sg1000_dev: 1 KiB mirrored RAM, TMS9918A VBlank IRQ, SN76489 PSG, i8255 joysticks;
# - sg1000_low / lower_sg1000_low: boots a synthetic Z80 cartridge rendering TMS9918A tiles + sprite,
#   handling VBlank IM 1 IRQs, playing SN76489 audio, and verifying pixels, audio and frame hash;
# - sg1000_mkrom / sg1000_kit: runs a generated .sg cartridge in kit.sg1000.z80.hle.
if(XSPE_MACHINE STREQUAL "sg1000")
    set(sg1000_t ${CMAKE_CURRENT_LIST_DIR})
    set(sg1000_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_Z80}
                    ${XSPE_TMS9918A} ${XSPE_TMS9918} ${XSPE_SN76489} ${XSPE_I8255} ${XSPE_SG1000})
    xspe_eval_test(sg1000_dev ${sg1000_lisp} ${sg1000_t}/dev.lisp)
    xspe_eval_test(sg1000_low ${sg1000_lisp} ${sg1000_t}/low.lisp ${sg1000_t}/run.lisp)
    xspe_lower_test(sg1000_low ${sg1000_lisp} ${sg1000_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "sg1000" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(sg1000_out ${CMAKE_CURRENT_BINARY_DIR}/sg1000)
        add_test(NAME sg1000_mkrom
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkrom.py ${sg1000_out}/test.sg)
        set_tests_properties(sg1000_mkrom PROPERTIES FIXTURES_SETUP sg1000_mkrom)
        add_test(NAME sg1000_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0xC000 ${sg1000_out}/test.sg)
        set_tests_properties(sg1000_kit PROPERTIES FIXTURES_REQUIRED sg1000_mkrom
            PASS_REGULAR_EXPRESSION "frame 2 hash F32767D1C4FA93E5 size 256x192.*peek 0000C000 0000025A")
    endif()
endif()
