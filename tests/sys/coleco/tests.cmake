# SPDX-License-Identifier: GPL-3.0-or-later
# The ColecoVision machine (src/sys/coleco), in a build of it (XSPE_MACHINE=coleco):
# - coleco_dev: 1 KiB mirrored RAM, joystick/keypad mode mux, TMS9918A VBlank NMI, SN76489 PSG;
# - coleco_low / lower_coleco_low: boots a 55h AAh Z80 cartridge rendering Graphics II tile + sprite,
#   handling VBlank NMI at 8021h, playing SN76489 tone, and verifying pixels, audio and frame hash;
# - coleco_mkrom / coleco_kit: runs a generated .col cartridge in kit.coleco.z80.hle.
if(XSPE_MACHINE STREQUAL "coleco")
    set(coleco_t ${CMAKE_CURRENT_LIST_DIR})
    set(coleco_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_Z80}
                    ${XSPE_TMS9918A} ${XSPE_TMS9918} ${XSPE_SN76489} ${XSPE_COLECO})
    xspe_eval_test(coleco_dev ${coleco_lisp} ${coleco_t}/dev.lisp)
    xspe_eval_test(coleco_low ${coleco_lisp} ${coleco_t}/low.lisp ${coleco_t}/run.lisp)
    xspe_lower_test(coleco_low ${coleco_lisp} ${coleco_t}/low.lisp)
endif()
if(XSPE_MACHINE STREQUAL "coleco" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        set(coleco_out ${CMAKE_CURRENT_BINARY_DIR}/coleco)
        add_test(NAME coleco_mkrom
            COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/mkrom.py ${coleco_out}/test.col)
        set_tests_properties(coleco_mkrom PROPERTIES FIXTURES_SETUP coleco_mkrom)
        add_test(NAME coleco_kit
            COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
                --frame-hash 1 --peek 0x6000 ${coleco_out}/test.col)
        set_tests_properties(coleco_kit PROPERTIES FIXTURES_REQUIRED coleco_mkrom
            PASS_REGULAR_EXPRESSION "frame 2 hash 8061ECDF83A3F865 size 256x192.*peek 00006000 00000255")
    endif()
endif()
