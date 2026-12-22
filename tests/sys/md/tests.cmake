# SPDX-License-Identifier: GPL-3.0-or-later
# The Mega Drive machine (src/sys/md), in a build of it (XSPE_MACHINE=md:
# the 68000's bus accesses go through the machine's memory map,
# src/isa/m68k/bus.lisp): the hardware on hand-made cases (md_dev: memory
# map and mirrors, SRAM, Z80 bus request, TMSS, I/O and 3-button pad,
# YM2612 timers A and B, VDP ports, DMA, rendering, shadow/highlight,
# sprites, interrupts, and a hand-assembled 68000 program on the bus), and
# a game run when XSPE_TEST_MD_GAME is set (gamerun_md_game: Vectorman
# (USA, Europe), 1800 frames, frame hashes every 200 frames).
if(XSPE_MACHINE STREQUAL "md")
    set(md_t ${CMAKE_CURRENT_LIST_DIR})
    set(md_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_M68K} ${XSPE_Z80} ${XSPE_SN76489} ${XSPE_MD})
    xspe_eval_test(md_dev ${md_lisp} ${md_t}/dev.lisp)
    # the battery RAM's file: none, whole, longer, half, a full disk, one that cannot be read (tests/lib/onefile.lisp)
    xspe_eval_test(md_save_file ${md_lisp} ${PROJECT_SOURCE_DIR}/tests/lib/onefile.lisp ${md_t}/saves.lisp)
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(md_hidpad ${md_lisp} ${XSPE_HID_PROVE} ${md_t}/hidpad.lisp)

    include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
    xspe_test_input(XSPE_TEST_MD_GAME FILEPATH
        "a Mega Drive cartridge image for the game run gamerun_md_game (its hashes: Vectorman (USA, Europe), 1800 frames)"
        gamerun_md_game)
    if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_MD_GAME_GIVEN AND XSPE_KIT_RUNS)
        add_custom_target(gamerun_md_game
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DROM=${XSPE_TEST_MD_GAME}"
                -DEXPECTED=${XSPE_GOLDEN_DIR}/md_game.out -DOUT=${CMAKE_CURRENT_BINARY_DIR}/md_game
                -DFRAMES=1800 -DEVERY=200 ${xspe_golden_args} -P ${md_t}/game.cmake
            DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    endif()
endif()
