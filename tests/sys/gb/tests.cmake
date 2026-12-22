# SPDX-License-Identifier: GPL-3.0-or-later
# The Game Boy machine (src/sys/gb), in a build of it (XSPE_MACHINE=gb): the hardware on hand-made cases, its bus
# driven from the test with no CPU (gb_dev: the boot ROM's end state, the timer, the controllers, the PPU, the OAM
# DMA, the buttons, the serial port, the APU, against Pan Docs' values).
if(XSPE_MACHINE STREQUAL "gb")
    set(gb_t ${CMAKE_CURRENT_LIST_DIR})
    set(gb_lisp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_GBSM83} ${XSPE_PSG} ${XSPE_GB})
    xspe_eval_test(gb_dev ${gb_lisp} ${gb_t}/dev.lisp)
    # the battery RAM's file: none, whole, longer, half, a full disk, one that cannot be read (tests/lib/onefile.lisp)
    xspe_eval_test(gb_save_file ${gb_lisp} ${PROJECT_SOURCE_DIR}/tests/lib/onefile.lisp ${gb_t}/saves.lisp)
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(gb_hidpad ${gb_lisp} ${XSPE_HID_PROVE} ${gb_t}/hidpad.lisp)
    # the APU's frames through the audio state to the reference host: their hash, and today's stream from them
    xspe_eval_test(gb_audio ${gb_lisp} ${gb_t}/audio.lisp)
endif()
# a save state brings the sound channels back, and one of another version is refused (mkstate.py makes the cartridge)
if(XSPE_MACHINE STREQUAL "gb" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
    find_program(XSPE_PYTHON3 python3)
    if(XSPE_PYTHON3)
        set(gb_out ${CMAKE_CURRENT_BINARY_DIR}/gb)
        file(MAKE_DIRECTORY ${gb_out})
        add_test(NAME gb_state_image COMMAND ${XSPE_PYTHON3} ${CMAKE_CURRENT_LIST_DIR}/mkstate.py ${gb_out}/state.gb)
        set_tests_properties(gb_state_image PROPERTIES FIXTURES_SETUP gb_state_image)
        add_test(NAME gb_state COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DIMAGE=${gb_out}/state.gb
            -DPEEK=0xC000 -DON=000000F3 -DOFF=000000F1 -DPYTHON=${XSPE_PYTHON3} -DOUT=${gb_out}/state
            -P ${PROJECT_SOURCE_DIR}/tests/run/statesnd.cmake)
        set_tests_properties(gb_state PROPERTIES FIXTURES_REQUIRED gb_state_image)
    endif()
endif()
