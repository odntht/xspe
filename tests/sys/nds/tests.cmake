# SPDX-License-Identifier: GPL-3.0-or-later
# The DS machine (src/sys/nds) as a program, on a card image the user has (never in git): gamerun_nds_game boots it
# and runs FRAMES frames with no presenter (game.cmake), printing only the run's own summary lines.
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
if(XSPE_MACHINE STREQUAL "nds")
    xspe_test_input(XSPE_TEST_NDS_GAME FILEPATH "a DS card image (.nds) for the game run gamerun_nds_game" gamerun_nds_game)
endif()
if(XSPE_MACHINE STREQUAL "nds" AND TARGET ${XSPE_PREFIX} AND XSPE_TEST_NDS_GAME_GIVEN
        AND XSPE_KIT_RUNS)
    add_custom_target(gamerun_nds_game
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DGAME=${XSPE_TEST_NDS_GAME}" -DFRAMES=60
            -P ${CMAKE_CURRENT_LIST_DIR}/game.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
endif()
# The display's glue as the board drives it (src/sys/nds/gpu.lisp, with
# boardfix.lisp standing in for the board's package and accessors, so no
# machine build is needed): engine A and B's lines, the 3D picture as BG0,
# POWCNT1's screen swap, GXFIFO's IRQ, the frame of both screens.
set(nds_t ${CMAKE_CURRENT_LIST_DIR})
set(nds_gpu_board ${XSPE_CORE} ${XSPE_LIB} ${XSPE_NDSGX} ${XSPE_NDS2D} ${nds_t}/boardfix.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nds/gpu.lisp ${nds_t}/gpuboard.lisp)
xspe_eval_test(nds_gpu_board ${nds_gpu_board} ${nds_t}/runboard.lisp)
xspe_lower_test(nds_gpu_board ${nds_gpu_board})
# The board on a program of its own (boot.lisp, in a build of the DS: XSPE_MACHINE=nds), no card image:
# the direct boot's MAC address, the IPC send FIFO's bits, its interrupt and the ARM7's latency.
if(XSPE_MACHINE STREQUAL "nds")
    set(nds_boot ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
        ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/boot.lisp)
    # its IPC half is the HLE ARM7's answer, so the hle mode's alone
    if(XSPE_HLE)
        xspe_eval_test(nds_boot ${nds_boot} ${nds_t}/runboot.lisp)
        xspe_lower_test(nds_boot ${nds_boot})
    endif()
    # The HLE ARM7 on requests of its own (arm7.lisp): the sound commands' numbering by SDK build, power request 61h.
    if(XSPE_HLE)
        set(nds_arm7 ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
            ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/arm7.lisp)
        xspe_eval_test(nds_arm7 ${nds_arm7} ${nds_t}/runarm7.lisp)
        xspe_lower_test(nds_arm7 ${nds_arm7})
    endif()
    # the option of the machine's two screens (window_layout tests what it does) is in the command line
    add_test(NAME nds_screens_option COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --help)
    set_tests_properties(nds_screens_option PROPERTIES PASS_REGULAR_EXPRESSION "--screens LAYOUT")
    # the card's save chip, each kind (savechip.lisp)
    set(nds_save_chip ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
        ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/savechip.lisp)
    xspe_eval_test(nds_save_chip ${nds_save_chip} ${nds_t}/runboot.lisp)
    xspe_lower_test(nds_save_chip ${nds_save_chip})
    # --check-bands: frames whose memories change between their lines, made a second time in bands (bands.lisp)
    set(nds_bands ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
        ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/bands.lisp)
    xspe_eval_test(nds_bands ${nds_bands} ${nds_t}/runboot.lisp)
    xspe_lower_test(nds_bands ${nds_bands})
    # what of the save files is the run's and in no save state (staterun.lisp)
    xspe_eval_test(nds_state_run ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D}
        ${XSPE_GBADS} ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/savechip.lisp ${nds_t}/staterun.lisp)
    # the rest of a save file longer than the save memory, on a host that cannot give it (savetail.lisp)
    set(nds_save_tail ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
        ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7})
    xspe_eval_test(nds_save_tail ${nds_save_tail} ${nds_t}/savetail.lisp)
    # sleep: HALTCNT's mode 3 stops the board, the ARM7's interrupts wake it (sleep.lisp)
    set(nds_sleep ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
        ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/sleep.lisp)
    xspe_eval_test(nds_sleep ${nds_sleep} ${nds_t}/runboot.lisp)
    xspe_lower_test(nds_sleep ${nds_sleep})
    # lle: a card's start from its reset (cardstart.lisp), on a table and a card of our own
    if(NOT XSPE_SERVICES)
        set(nds_card_start ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D}
            ${XSPE_GBADS} ${XSPE_NDS} ${nds_t}/cardstart.lisp)
        xspe_eval_test(nds_card_start ${nds_card_start} ${nds_t}/runboot.lisp)
        xspe_lower_test(nds_card_start ${nds_card_start})
    endif()
    # The sound output's sources on channels of its own (sndout.lisp): SOUNDCNT bits 8-13.
    set(nds_sndo ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D} ${XSPE_GBADS}
        ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/sndout.lisp)
    xspe_eval_test(nds_sound_out ${nds_sndo} ${nds_t}/runsndo.lisp)
    xspe_lower_test(nds_sound_out ${nds_sndo})
    # the BIOS7's sound tables through its calls (bios7snd.lisp): the BIOSes that xspe answers for
    if(XSPE_SERVICES)
        set(nds_bios7_sound ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D}
            ${XSPE_GBADS} ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/bios7snd.lisp)
        xspe_eval_test(nds_bios7_sound ${nds_bios7_sound} ${nds_t}/runboot.lisp)
        xspe_lower_test(nds_bios7_sound ${nds_bios7_sound})
        # CpuFastSet of both BIOSes (bioscopy.lisp)
        set(nds_bios_copy ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D}
            ${XSPE_GBADS} ${XSPE_NDS} ${XSPE_BIOS} ${XSPE_ARM7} ${nds_t}/bioscopy.lisp)
        xspe_eval_test(nds_bios_copy ${nds_bios_copy} ${nds_t}/runboot.lisp)
        xspe_lower_test(nds_bios_copy ${nds_bios_copy})
    endif()
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(nds_hidpad ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDSGX} ${XSPE_NDS2D}
        ${XSPE_GBADS} ${XSPE_NDS} ${XSPE_HID_PROVE} ${nds_t}/hidpad.lisp)
endif()
# Both CPUs on a card of our own (card.s, card9.s, card7.s; mkcard.cmake: llvm-mc and llvm-objcopy), which has no
# SDK's module parameters, so its ARM7 program runs: the ARM9 sends a word over the IPC FIFO and the ARM7 answers it
# plus 1, reads the RTC's date (2026-01-01, a Thursday: --deterministic) and the firmware flash's JEDEC ID over SPI,
# says a line on the debug port and sends both; the ARM9 says the three words, then the ARM7 turns the power off.
# (hle and mle: lle starts a card through a firmware)
if(XSPE_MACHINE STREQUAL "nds" AND TARGET ${XSPE_PREFIX} AND XSPE_SERVICES)
    find_program(XSPE_LLVM_MC llvm-mc)
    find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
    if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
        message(STATUS "nds_arm7_card, nds_rec, nds_rec_same: not registered, they need llvm-mc and llvm-objcopy")
    else()
        set(nds_out ${CMAKE_CURRENT_BINARY_DIR}/nds)
        add_test(NAME nds_card COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY}
            -DSRC=${nds_t} -DOUT=${nds_out} -P ${nds_t}/mkcard.cmake)
        set_tests_properties(nds_card PROPERTIES FIXTURES_SETUP nds_card)
        add_test(NAME nds_arm7_card COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 60 ${nds_out}/arm7.nds)
        set_tests_properties(nds_arm7_card PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "card: 'XSPEARM7TEST' .*its own ARM7 program.*\nnds: arm7 debug: arm7: done\nnds: debug: arm9: ipc 00001235 rtc 04010126 jedec 00124020\nnds: the ARM7 turned the power off .*run: the program ended\n.*run: ARM7 instructions [0-9]+, its registers not described 0,")
        # nds_arm7_dma: dma.nds, whose ARM7 program (dma7.s) copies with each of its DMA channels, at once and at the
        # vertical blank, and leaves what it saw at 02300000h (dma7.s's header says what each word is)
        add_test(NAME nds_arm7_dma COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
            --peek 0x02300000 ${nds_out}/dma.nds)
        set_tests_properties(nds_arm7_dma PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "does not reach here: nothing is copied.*peek 02300000 11111111\npeek 02300004 22222222\npeek 02300008 33333333\npeek 0230000C 00000000\npeek 02300010 44000003\npeek 02300014 00000100\npeek 02300018 11112222\npeek 0230001C 11111111\npeek 02300020 00000000\npeek 02300024 11112222\npeek 02300028 22222222\npeek 0230002C 96600001\npeek 02300030 00040000\npeek 02300034 B4000001\npeek 02300038 600D600D")
        # nds_sdk_card: the same programs behind an SDK's module parameters (sdk.nds). hle answers in the ARM7's
        # place and runs none of its instructions; mle has no HLE ARM7 and runs the card's, with the same lines
        add_test(NAME nds_sdk_card COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --log 1 --frames 60 ${nds_out}/sdk.nds)
        if(XSPE_HLE)
            set(nds_sdk_lines "SDK 04000000.*loaded; not run, the HLE ARM7 answers in its place")
            set_tests_properties(nds_sdk_card PROPERTIES FAIL_REGULAR_EXPRESSION "run: ARM7 instructions")
        else()
            set(nds_sdk_lines "SDK 04000000.*run: this build has no HLE ARM7.*\nnds: debug: arm9: ipc 00001235 rtc 04010126 jedec 00124020\nnds: the ARM7 turned the power off")
        endif()
        set_tests_properties(nds_sdk_card PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "${nds_sdk_lines}")
        # nds_arm7_rtc: rtc.nds, whose ARM7 program (rtc7.s) sets the RTC's date, waits for its alarm over a month's
        # end and counts its 16 Hz, and leaves what it saw at 02300000h (rtc7.s's header says what each word is)
        add_test(NAME nds_arm7_rtc COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 200
            --peek 0x02300000 ${nds_out}/rtc.nds)
        set_tests_properties(nds_arm7_rtc PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 03280227\npeek 02300004 00585963\npeek 02300008 00000012\npeek 0230000C 04010327\npeek 02300010 00000000\npeek 02300014 00000002\npeek 02300018 00000001\npeek 0230001C 00010527\npeek 02300020 00010100\npeek 02300024 00000010\npeek 02300028 600D600D")
        # nds_rec: rec.nds (rec9.s, rec7.s), the ARM9's code the recompiler runs a block at a time (rec9.s's
        # header lists what it checks); nds_rec_same (a build whose ARM9 is recompiled): both cards run
        # interpreted and recompiled, the same lines and state hash (tests/sys/gba/same.cmake)
        add_test(NAME nds_rec COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
            --peek 0x02300000 ${nds_out}/rec.nds)
        set_tests_properties(nds_rec PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 A000001F\npeek 02300004 0000001F\npeek 02300008 00000001\npeek 0230000C 00000002\npeek 02300010 00000001\npeek 02300014 00000003\npeek 02300018 00000001\npeek 0230001C 00000002\npeek 02300020 00000096\npeek 02300024 600D600D")
        if(XSPE_MACHINE_REC_PAIRS AND NOT XSPE_MACHINE_INTERP)
            # nds_rec_links: rec.nds's ARM9 runs go on from block to block through links
            add_test(NAME nds_rec_links COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
                --frames 10 --log 1 --peek 0x02300000 ${nds_out}/rec.nds)
            set_tests_properties(nds_rec_links PROPERTIES FIXTURES_REQUIRED nds_card
                PASS_REGULAR_EXPRESSION "runs that went on through links [1-9][0-9]*,.*peek 02300024 600D600D")
            add_test(NAME nds_rec_same COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                "-DROMS=${nds_out}/arm7.nds;${nds_out}/rec.nds" -DFRAMES=60
                -P ${PROJECT_SOURCE_DIR}/tests/sys/gba/same.cmake)
            set_tests_properties(nds_rec_same PROPERTIES FIXTURES_REQUIRED nds_card)
        endif()
        # nds_arm7_capture: capture.nds, whose ARM7 program (cap7.s) captures a channel's ramp with both units, then a
        # buffer that a channel plays while it is captured, and leaves what it saw at 02300000h (cap7.s's header says
        # what each word is)
        add_test(NAME nds_arm7_capture COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 10 --peek 0x02300000 ${nds_out}/capture.nds)
        set_tests_properties(nds_arm7_capture PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 0000000F\npeek 02300004 0000000F\npeek 02300008 00000C04\npeek 0230000C 5AFE5AFE\npeek 02300010 5AFE5AFE\npeek 02300014 00000200\npeek 02300018 00000300\npeek 0230001C 00000380\npeek 02300020 600D600D")
        # nds_screens: show.nds (show9.s: a gradient on the top screen, magenta on the bottom) headless, then in the
        # build's windows on an Xvfb of its own (SDL's x11 driver, Vulkan on lavapipe only), each window's pixels
        # read back (xwd) and compared with the headless picture at the places of the layout picked
        # (tests/window/screens.py; docs/window.md, "Layout"): a multiplexing build's two windows and a build
        # without it the same pixels per screen; _portrait on a 600x1000 screen (the native column), _small on
        # 300x500
        find_program(XSPE_XWD xwd)
        find_program(XSPE_XWININFO xwininfo)
        find_program(XSPE_PYTHON3 python3)
        set(nds_lvp /usr/local/share/vulkan/icd.d/lvp_icd.x86_64.json)
        if(XSPE_XWD AND XSPE_XWININFO AND XSPE_PYTHON3 AND EXISTS ${nds_lvp} AND XSPE_WINDOW_HOST_IS STREQUAL "sdl3"
                AND XSPE_GPU STREQUAL "vk")
            foreach(s "landscape;1280x720x24" "portrait;600x1000x24" "small;300x500x24")
                list(GET s 0 n)
                list(GET s 1 scr)
                add_test(NAME nds_screens_${n} COMMAND ${CMAKE_COMMAND} -E env VK_DRIVER_FILES=${nds_lvp}
                    VK_ICD_FILENAMES=${nds_lvp} XSPE_XVFB_SCREEN=${scr} --unset=DISPLAY
                    ${XSPE_PYTHON3} ${PROJECT_SOURCE_DIR}/tests/window/screens.py --kit $<TARGET_FILE:${XSPE_PREFIX}>
                    --card ${nds_out}/show.nds --out ${nds_out}/screens_${n}
                    --xvfb ${PROJECT_SOURCE_DIR}/tests/window/xvfb.sh)
                set_tests_properties(nds_screens_${n} PROPERTIES FIXTURES_REQUIRED nds_card RUN_SERIAL TRUE
                    TIMEOUT 300 SKIP_REGULAR_EXPRESSION "skipped" PASS_REGULAR_EXPRESSION "the same pixels")
            endforeach()
        endif()
        # nds_gba_slot: slot.nds, whose two programs (slot9.s, slot7.s) read the empty GBA slot, each with and without
        # it, and leave what they saw at 02300000h (slot9.s's header says what each word is)
        add_test(NAME nds_gba_slot COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
            --peek 0x02300000 ${nds_out}/slot.nds)
        set_tests_properties(nds_gba_slot PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 00000000\npeek 02300004 FE09FE08\npeek 02300008 00000009\npeek 0230000C FFFFFFFF\npeek 02300010 FFFFFFFF\npeek 02300014 00000000\npeek 02300018 FE09FE08\npeek 0230001C 600D600D")
        # nds_gba_card: gba.nds (gba9.s, gba7.s) with the GBA cartridge gba.gba in the slot: both CPUs read its ROM and
        # read and write its SRAM, with and without the slot (gba9.s's header says what each word is); nds_gba_flash:
        # gbafl9.s drives flash.gba's flash; nds_gba_save: the SRAM's file (gbasave.cmake)
        add_test(NAME nds_gba_card COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 10 --gba-card ${nds_out}/gba.gba --peek 0x02300000 ${nds_out}/gba.nds)
        set_tests_properties(nds_gba_card PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 11223344\npeek 02300004 00005566\npeek 02300008 00000033\npeek 0230000C FF09FF08\npeek 02300010 CAFEF00D\npeek 02300014 FFFFFFFF\npeek 02300018 0000FF5A\npeek 0230001C 000000BE\npeek 02300020 55667788\npeek 02300024 BEEFFF5A\npeek 02300028 00000000\npeek 0230002C 00000000\npeek 02300030 11223344\npeek 02300034 BEEFFF5A\npeek 02300038 00000000\npeek 0230003C 000000A5\npeek 02300040 600D600D\npeek 02300044 00004433")
        add_test(NAME nds_gba_flash COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 10 --gba-card ${nds_out}/flash.gba --peek 0x02300000 ${nds_out}/gbafl.nds)
        set_tests_properties(nds_gba_flash PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 00001362\npeek 02300004 0000005A\npeek 02300008 0000000A\npeek 0230000C 000000FF\npeek 02300010 0000000A\npeek 02300014 000000FF\npeek 02300018 00000033\npeek 0230001C 000000FF\npeek 02300020 600D600D")
        add_test(NAME nds_gba_save COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DCARDS=${nds_out} -DFS=${nds_out}/gbafs -P ${nds_t}/gbasave.cmake)
        set_tests_properties(nds_gba_save PROPERTIES FIXTURES_REQUIRED nds_card)
        # nds_arm7_vram: vram.nds, whose ARM7 reads, writes and runs code in the VRAM banks that the ARM9 gives it (vram9.s's
        # header says what each word is)
        add_test(NAME nds_arm7_vram COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 10 --peek 0x02300000 ${nds_out}/vram.nds)
        set_tests_properties(nds_arm7_vram PROPERTIES FIXTURES_REQUIRED nds_card
            PASS_REGULAR_EXPRESSION "peek 02300000 00000300\npeek 02300004 00000303\npeek 02300008 0D0D0D0D\npeek 0230000C 0D0D0D0D\npeek 02300010 00000042\npeek 02300014 00000000\npeek 02300018 0C0C0C0C\npeek 0230001C 00000000\npeek 02300020 00000302\npeek 02300024 600D600D")
        # nds_arm7_wifi: wifi.nds, whose ARM7 program (wifi7.s) drives the Wi-Fi with nobody in the air and leaves
        # what it saw at 02300000h (wifi7.s's header says what each word is)
        add_test(NAME nds_arm7_wifi COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 10 --peek 0x02300000 ${nds_out}/wifi.nds)
        set_tests_properties(nds_arm7_wifi PROPERTIES FIXTURES_REQUIRED nds_card TIMEOUT 60
            PASS_REGULAR_EXPRESSION "peek 02300000 14400000\npeek 02300004 08000302\npeek 02300008 12345678\npeek 0230000C 00005678\npeek 02300010 005A006D\npeek 02300014 00070003\npeek 02300018 01040104\npeek 0230001C 22221111\npeek 02300020 00004000\npeek 02300024 00000001\npeek 02300028 00000001\npeek 0230002C 00000082\npeek 02300030 00000001\npeek 02300034 01000000\npeek 02300038 00000001\npeek 0230003C 0000000F\npeek 02300040 600D600D\npeek 02300044 00840001\npeek 02300048 0000FFFF\npeek 0230004C 00000001\npeek 02300050 00020005\npeek 02300054 00000100\npeek 02300058 00001000\npeek 0230005C 00010000\npeek 02300060 00010000")
        # nds_state: show.nds saved, loaded in another process and run on, and states of other versions (state.cmake)
        find_program(XSPE_PYTHON3 python3)
        if(XSPE_PYTHON3)
            add_test(NAME nds_state COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DIMAGE=${nds_out}/show.nds -DPYTHON=${XSPE_PYTHON3} -DOUT=${nds_out}/state -P ${nds_t}/state.cmake)
            set_tests_properties(nds_state PROPERTIES FIXTURES_REQUIRED nds_card)
        endif()
        # nds_save_file: save.nds (save7.s), its save memory kept from one run to the next (savefile.cmake)
        add_test(NAME nds_save_file COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DCARDS=${nds_out} -DFS=${nds_out}/savefs -P ${nds_t}/savefile.cmake)
        set_tests_properties(nds_save_file PROPERTIES FIXTURES_REQUIRED nds_card)
        # nds_card_owner: owner.nds, whose two programs (owner9.s, owner7.s) ask the card for its chip ID with the
        # slot theirs and not, and leave what they saw at 02300000h (owner9.s's header says what each word is)
        add_test(NAME nds_card_owner COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --frames 10 --peek 0x02300000 ${nds_out}/owner.nds)
        set_tests_properties(nds_card_owner PROPERTIES FIXTURES_REQUIRED nds_card TIMEOUT 60
            PASS_REGULAR_EXPRESSION "peek 02300000 000100C2\npeek 02300004 00080000\npeek 02300008 0000E8FF\npeek 0230000C FFFFFFFF\npeek 02300010 00000000\npeek 02300014 00000000\npeek 02300018 0000E880\npeek 0230001C 000100C2\npeek 02300020 00080000\npeek 02300024 600D600D\npeek 02300028 AF400001\npeek 0230002C 12345678\npeek 02300030 87654321\npeek 02300034 87654321\npeek 02300038 00000000")
    endif()
endif()
# lle: both CPUs from their reset vectors in two BIOSes of our own, with a firmware of our own (bios9.s, bios7.s,
# firm.s; mkcold.cmake): their SVC vectors, the BIOSes read as data, the ARM7's closed to code outside it, the
# flash over SPI (bios9.s's and bios7.s's headers say what each word is). nds_cold_boot_none: without the images the
# run is refused and says which it needs
if(XSPE_MACHINE STREQUAL "nds" AND TARGET ${XSPE_PREFIX} AND NOT XSPE_SERVICES)
    find_program(XSPE_LLVM_MC llvm-mc)
    find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
    if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
        message(STATUS "nds_cold_boot: not registered, it needs llvm-mc and llvm-objcopy")
    else()
        set(nds_out ${CMAKE_CURRENT_BINARY_DIR}/nds)
        add_test(NAME nds_cold_images COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY}
            -DSRC=${nds_t} -DOUT=${nds_out} -P ${nds_t}/mkcold.cmake)
        set_tests_properties(nds_cold_images PROPERTIES FIXTURES_SETUP nds_cold_images)
        add_test(NAME nds_cold_boot COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 5
            --bios9 ${nds_out}/bios9.bin --bios7 ${nds_out}/bios7.bin --firmware ${nds_out}/firm.bin --peek 0x02000000)
        set_tests_properties(nds_cold_boot PROPERTIES FIXTURES_REQUIRED nds_cold_images
            PASS_REGULAR_EXPRESSION "peek 02000000 45505358\npeek 02000004 00000072\npeek 02000008 FFFFFFFF\npeek 0200000C 600D600D\npeek 02000010 00000042\npeek 02000014 B1059B10\npeek 02000018 00000000\npeek 0200001C 600D600D")
        # nds_cold_touch*: the pen down (touch.pad): the samples that the calibration in the firmware's user settings
        # maps back to its pixel: the older copy's when the newer has a broken CRC, the second's when the first is
        # erased, and 16 times the pixel, said, with no right CRC (mkcold.cmake)
        foreach(t "|firm|peek 02000040 000004D8\npeek 02000044 00000A3E"
                  "_second|firm2|peek 02000040 000004D8\npeek 02000044 00000A3E"
                  "_none|firm0|hold no touch calibration.*peek 02000040 000004C0\npeek 02000044 00000730")
            string(REPLACE "|" ";" t "${t}")
            list(GET t 0 name)
            list(GET t 1 firm)
            list(GET t 2 says)
            add_test(NAME nds_cold_touch${name} COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
                --deterministic --frames 5 --bios9 ${nds_out}/bios9.bin --bios7 ${nds_out}/bios7.bin
                --firmware ${nds_out}/${firm}.bin --pad-script ${nds_t}/touch.pad --peek 0x02000040)
            set_tests_properties(nds_cold_touch${name} PROPERTIES FIXTURES_REQUIRED nds_cold_images
                PASS_REGULAR_EXPRESSION "${says}")
        endforeach()
        # nds_cold_settings: what fwset7.s writes of the firmware's flash, kept with --saves (fwsave.cmake)
        add_test(NAME nds_cold_settings COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DIMAGES=${nds_out} -DFS=${nds_out}/fwfs -P ${nds_t}/fwsave.cmake)
        set_tests_properties(nds_cold_settings PROPERTIES FIXTURES_REQUIRED nds_cold_images)
        # nds_cold_boot_no_*: each other thing the run refuses, by its name: no ARM7 BIOS, no firmware, a file of
        # another size (the ARM7 BIOS given as the ARM9's), a card image too short to be one
        function(nds_refused name says)
            add_test(NAME nds_cold_boot_no_${name} COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu
                --frames 1 ${ARGN})
            set_tests_properties(nds_cold_boot_no_${name} PROPERTIES FIXTURES_REQUIRED nds_cold_images
                PASS_REGULAR_EXPRESSION "${says}")
        endfunction()
        nds_refused(bios7 "ARM7 BIOS: give the image of it" --bios9 ${nds_out}/bios9.bin)
        nds_refused(firmware "firmware: give the image of it" --bios9 ${nds_out}/bios9.bin
            --bios7 ${nds_out}/bios7.bin)
        nds_refused(size "--bios9 names is not the DS's ARM9 BIOS: 16384 bytes, not 4096"
            --bios9 ${nds_out}/bios7.bin)
        nds_refused(card "card: 9 bytes is no DS card image" --bios9 ${nds_out}/bios9.bin
            --bios7 ${nds_out}/bios7.bin --firmware ${nds_out}/firm.bin ${nds_out}/short.nds)
    endif()
    add_test(NAME nds_cold_boot_none COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --frames 1)
    set_tests_properties(nds_cold_boot_none PROPERTIES PASS_REGULAR_EXPRESSION "ARM9 BIOS: give the image of it \\(--bios9 FILE")
endif()
