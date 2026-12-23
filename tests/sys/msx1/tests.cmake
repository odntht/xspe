# SPDX-License-Identifier: GPL-3.0-or-later
# The MSX1 machine (src/sys/msx1), in a build of it (XSPE_MACHINE=msx1):
# - msx1_dev: i8255 slot banking, TMS9918A VRAM/VBlank IRQ, AY-3-8910 tone + joystick Port A;
# - msx1_low / lower_msx1_low: boots an AB-header Z80 cartridge rendering TMS9918A tiles + sprite,
#   handling VBlank IM 1 IRQs, playing AY-3-8910 audio, and verifying pixels, audio and frame hash;
# - msx1_mkrom / msx1_kit: runs a generated .rom cartridge in kit.msx1.z80.hle.
if(XSPE_MACHINE STREQUAL "msx1")
    set(msx1_t ${CMAKE_CURRENT_LIST_DIR})
    set(msx1_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_Z80}
                  ${XSPE_TMS9918A} ${XSPE_TMS9918} ${XSPE_AY8910} ${XSPE_I8255} ${XSPE_MSX1})
    xspe_eval_test(msx1_dev ${msx1_lisp} ${msx1_t}/dev.lisp)
    xspe_eval_test(msx1_low ${msx1_lisp} ${msx1_t}/low.lisp ${msx1_t}/run.lisp)
    xspe_lower_test(msx1_low ${msx1_lisp} ${msx1_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "msx1" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(msx1_out ${CMAKE_CURRENT_BINARY_DIR}/msx1)
        add_test(NAME msx1_mkrom
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkrom.py ${msx1_out}/test.rom)
        set_tests_properties(msx1_mkrom PROPERTIES FIXTURES_SETUP msx1_mkrom)
        add_test(NAME msx1_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0xC000 ${msx1_out}/test.rom)
        set_tests_properties(msx1_kit PROPERTIES FIXTURES_REQUIRED msx1_mkrom
            PASS_REGULAR_EXPRESSION "frame 2 hash F32767D1C4FA93E5 size 256x192.*peek 0000C000 00000242")
    endif()
endif()
