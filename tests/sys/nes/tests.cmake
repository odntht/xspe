# SPDX-License-Identifier: GPL-3.0-or-later
# The NES machine (src/sys/nes), in a build of it (XSPE_MACHINE=nes: the 2A03's bus cycles go through the
# machine's memory map, src/isa/m6502/bus.lisp): the hardware on hand-made cases, the bus's cycles made straight
# from the test (nes_dev: the map and its mirrors, the data bus, the controllers, the frame counter, VBlank and the
# $2002 race, the sprite DMA's cycles, the palette, a tile and a sprite drawn, sprite 0 hit at X 254), and the
# kit's options (--tv's refusal, --saves). PAL's clocks are nes_dev's last cases.
if(XSPE_MACHINE STREQUAL "nes")
    set(nes_t ${CMAKE_CURRENT_LIST_DIR})
    set(nes_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M6502} ${XSPE_NES})
    xspe_eval_test(nes_dev ${nes_lisp} ${nes_t}/dev.lisp)
    # the battery RAM's file: none, whole, longer, half, a full disk, one that cannot be read (tests/lib/onefile.lisp)
    xspe_eval_test(nes_save_file ${nes_lisp} ${PROJECT_SOURCE_DIR}/tests/lib/onefile.lisp ${nes_t}/saves.lisp)
    # the controller's solve onto the abstract HID state, its transform proved, its direct path from a PC keyboard's
    # bytes proved, and the path each input host gets (hidpad.lisp)
    xspe_eval_test(nes_hidpad ${nes_lisp} ${XSPE_HID_PROVE}
        ${PROJECT_SOURCE_DIR}/tests/dev/input/ps2/i386pkg.lisp
        ${PROJECT_SOURCE_DIR}/src/isa/x86/ia32/cost/i486.lisp ${nes_t}/hidpad.lisp)
    # nes_tv_other: --tv's refusal names the value given and the standards there are (no image is read)
    add_test(NAME nes_tv_other COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --no-gpu --deterministic --tv 3 none.nes)
    set_tests_properties(nes_tv_other PROPERTIES PASS_REGULAR_EXPRESSION
        "run: --tv 3 is no TV standard of the NES: 1 NTSC or 2 PAL")
    # nes_saves: --saves's file written, read back and written again; an image with no battery says so (saves.py)
    find_package(Python3 COMPONENTS Interpreter QUIET)
    if(Python3_Interpreter_FOUND)
        add_test(NAME nes_saves COMMAND ${Python3_EXECUTABLE} ${nes_t}/saves.py $<TARGET_FILE:${XSPE_PREFIX}>
            ${CMAKE_CURRENT_BINARY_DIR}/nes-saves)
        # nes_pcm_bits: a quiet tone of half a second through the build's device host (XSPE_AUDIO_HOST: oss on
        # XSPE_TEST_OSS_DEV, alsa on XSPE_TEST_ALSA_DEV, pulse or pipewire on the server's default sink): the
        # frames in the ring as the device took them are the reference host's file, bit for bit, none dropped. It is
        # a test of the device's pace (nothing dropped because the mixer waits for it): a build with no wait
        # (XSPE_AUDIO_PACE=free, the default of a tree with the tests) skips it, said
        if(XSPE_AUDIO_HOST_IS MATCHES "^(oss|alsa|pulse|pipewire)$" AND XSPE_AUDIO_FREE)
            add_test(NAME nes_pcm_bits COMMAND ${CMAKE_COMMAND} -E echo
                "the build does not wait for the device (XSPE_AUDIO_PACE=free): -DXSPE_AUDIO_PACE=device runs it: skipped")
            set_tests_properties(nes_pcm_bits PROPERTIES SKIP_REGULAR_EXPRESSION "skipped")
        elseif(XSPE_AUDIO_HOST_IS MATCHES "^(oss|alsa|pulse|pipewire)$")
            if(XSPE_AUDIO_HOST_IS STREQUAL "oss")
                set(nes_dev "${XSPE_TEST_OSS_DEV}")
            elseif(XSPE_AUDIO_HOST_IS STREQUAL "alsa")
                set(nes_dev "${XSPE_TEST_ALSA_DEV}")
            else()
                set(nes_dev -)
            endif()
            add_test(NAME nes_pcm_bits COMMAND ${Python3_EXECUTABLE} ${nes_t}/pcmbits.py $<TARGET_FILE:${XSPE_PREFIX}>
                ${CMAKE_CURRENT_BINARY_DIR}/nes-pcm ${XSPE_AUDIO_HOST_IS} "${nes_dev}")
            set_tests_properties(nes_pcm_bits PROPERTIES SKIP_RETURN_CODE 77 RUN_SERIAL ON)
        endif()
    endif()
endif()
