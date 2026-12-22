# SPDX-License-Identifier: GPL-3.0-or-later
# The Game Boy Advance (src/sys/gba), in a build of it (XSPE_MACHINE=gba): the emulator binary on cartridges made
# from this directory's assembly (mkrom.cmake: llvm-mc and llvm-objcopy; no game content):
# - gba_boot: boot.s from where the BIOS's boot ends, 10 frames: what it leaves at 03000000h (--peek): the BIOS
#   read from outside it after the boot (E129F000h), in the interrupt's handler (E25EF004h) and after a SWI
#   (E3A02004h); the open bus of a read of 01000000h, the word at pc + 8 (DEADBEEFh); three vertical blanks taken
#   by the HLE BIOS's interrupt entry and waited for by VBlankIntrWait from Thumb; a sum in Thumb (13BAh); a byte
#   to the palette in both halves (7F7Fh), one to the OAM lost (1234h); the end (600D600Dh); a halfword stored at an
#   odd address of the save memory, the byte of its lane there (AAh).
# - gba_devices: devices.s, 10 frames: a timer read at once after its start (its reload, at a prescaler of 1024);
#   DMA3 at once, words from the cartridge with its interrupt (DMA3CNT_H 4400h after it: bit 15 clear), halfwords
#   from one in IWRAM (its source held), and from the cartridge with its source held (it counts up there:
#   1234BEEFh); timer 0's interrupt waking the CPU from HALTCNT's halt, once (its handler stops it); the VCount
#   interrupt at line 100 (VCOUNT 64h in the handler), waited for by IntrWait; a DMA1 at each horizontal blank
#   between two vertical blanks: 160 units.
# - gba_eeprom: eeprom.s, the EEPROM save (its tag in the ROM) through DMA3 a bit a halfword: block 1 written,
#   reads of 0 while the write is busy, then 1 (9B4h of them: 115000 cycles at its loop's pace), the block asked for
#   and read back (its four first bits 0); gba_eeprom_file: the same with --saves, its file (savefile.cmake).
# - gba_bioscalls: bioscalls.s, the HLE BIOS's calls on inputs worked out by hand (the file's header lists them):
#   Div, Sqrt, ArcTan2, GetBiosChecksum, BitUnPack, LZ77, run length, the 8-bit difference unfilter, ObjAffineSet,
#   CpuFastSet's rounding, MidiKey2Freq, RegisterRamReset; at the edges: what BitUnPack carries and leaves out, a
#   copy or run past the size, a last byte without a pair.
# - gba_sound: sound.s, the sound's channels as SOUNDCNT_X shows them (a length running out, the sweep passing
#   2047, an envelope at 0 that keeps its channel on, the wave channel, the sound off and its registers then) and
#   FIFO A at timer 0's pace fed by DMA1: 5 transfers in 64 overflows, worked out by hand from the FIFO's rule.
# - gba_rtc: rtc.s, the clock on the GPIO port (its tag in the ROM) read bit by bit with --deterministic: the date
#   2026-01-01, a Thursday, 00:00:00 in BCD, the status register's 24-hour mode, the port's control read back.
# - gba_mirror: mirror.s, an image of 1 MiB: its mirrors up to 4 MiB, and what the bus gives past them
# - gba_bxpc: bxpc.s, BX to an A32 address with bit 1 set, from Thumb and from A32: the word below it runs, R15 keeps
#   the bit
# - gba_irqline: irqline.s, the vertical blank's interrupt masked, acknowledged and let in through IE, IF, IME and the
#   CPSR: taken when the line is up, and not after it went down
# - gba_idle: idle.s, the internal cycles of a shift by a register, SWP, a long multiply and a multiply whose condition
#   fails, counted by a timer
# - gba_waits: waits.s, the cycles of accesses in each region under eight values of WAITCNT, as waits.py works them out
#   (it prints the lines wanted here)
# - gba_rec: rec.s, code the recompiler runs a block at a time (the file's header lists it): MOVS's flags from a
#   rotated immediate in the middle of a block, a Thumb function in IWRAM changed by a store and by DMA3 between its
#   runs, loads in the middle of blocks (VCOUNT polled, words summed); a flag's commit left out where a later
#   instruction writes it (their count said), not where that one is conditional and does not run, nor where the
#   block's end reads it (a plain branch's block too); Thumb's NEGS native where its flags are dead, interpreted
#   where its V is read; an interpreted LDRBEQ in the middle of its block reading CMP's Z, though a later ADDS
#   writes Z; and the count of instructions emitted without their dead flags (isel's variants under a contract).
# - gba_wait_change: waitchange.s, WAITCNT changed between two runs of one loop: its cycles by the manual under each value,
#   with the cartridge's prefetch unit off and on
# - gba_rec_same (a build whose CPU is recompiled): every cartridge here run interpreted and recompiled, 10 frames
#   each (same.cmake): the same lines, frame hashes and state hash.
# - gba_rec_refill (the same builds): refill.s, code written over more lines than the board keeps: every block dropped,
#   and other code run at the same address. gba_rec_same compares its cycles, those of the new code.
# - gba_rec_trail (the same builds): the same at --log 2, which says the last 16 addresses run (SAY-TRAIL).
# - gba_rec_lines (the same builds): recdata.s, stores to the word after a function in IWRAM between its calls: one
#   line of code stored to (the function's own), none for the 60 stores beside it.
# - gba_rec_links (the same builds): recdata.s's loop goes on from block to block through links, and the store over
#   the function empties the cells that named its block.
# - gba_rec_thumb (the same builds): links.s, a Thumb loop of 10000 passes whose block goes on into itself through
#   its link (its passes enter fewer than 10000 runs), and one address that is code in both states, reached in turn
#   as Thumb and as ARM from one BX: each time the block of that state.
# Without llvm-mc or llvm-objcopy they are not added.
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
if(XSPE_MACHINE STREQUAL "gba")
    xspe_test_input(XSPE_GBA_TESTS_DIR PATH "a jsmolka/gba-tests checkout ([GBATESTS], docs/refs.md)" gba_jsmolka_*)
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(gba_hidpad ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDS2D}
        ${XSPE_PSG} ${XSPE_GBADS} ${XSPE_GBA} ${XSPE_HID_PROVE} ${CMAKE_CURRENT_LIST_DIR}/hidpad.lisp)
    # the save memory's file: none, whole, longer, half, a full disk, one that cannot be read (tests/lib/onefile.lisp)
    xspe_eval_test(gba_save_file ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_NDS2D} ${XSPE_PSG}
        ${XSPE_GBADS} ${XSPE_GBA} ${PROJECT_SOURCE_DIR}/tests/lib/onefile.lisp ${CMAKE_CURRENT_LIST_DIR}/saves.lisp)
endif()
if(NOT XSPE_MACHINE STREQUAL "gba" OR NOT TARGET ${XSPE_PREFIX})
    return()
endif()
# - gba_jsmolka_<rom>: jsmolka's gba-tests ([GBATESTS], from XSPE_GBA_TESTS_DIR, never in git), each ROM 300 frames
#   headless and its last frame shot (gbatests.py): the CPU's, the memory's, the BIOS's and the save memory's ROMs
#   pass with their failed test's register 0 and their verdict on the screen; the display ROMs' pictures are what
#   their source draws. Skipped without a presenter. Not registered: nes (it runs code the CPU's pipeline fetched
#   before a store changed it, not described: src/sys/gba/README.md) and unsafe (its README: it fails on the
#   console too).
find_package(Python3 COMPONENTS Interpreter QUIET)
if(XSPE_GBA_TESTS_DIR_GIVEN AND Python3_Interpreter_FOUND)
    foreach(rom arm thumb memory bios save_none save_sram save_flash64 save_flash128 ppu_hello ppu_shades ppu_stripes)
        add_test(NAME gba_jsmolka_${rom} COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/gbatests.py
            $<TARGET_FILE:${XSPE_PREFIX}> ${XSPE_GBA_TESTS_DIR} ${rom} ${CMAKE_CURRENT_BINARY_DIR}/gba-jsmolka/${rom})
        set_tests_properties(gba_jsmolka_${rom} PROPERTIES SKIP_RETURN_CODE 77 RUN_SERIAL TRUE)
    endforeach()
endif()
# - gba_suite: the timing tests of mGBA's test suite ([MGBASUITE], its ROM from XSPE_GBA_SUITE, never in git), whose
#   expected cycles a console gave: how many placements are right, by group, recompiled and interpreted (suite.py)
xspe_test_input(XSPE_GBA_SUITE FILEPATH "the ROM of mGBA's test suite ([MGBASUITE], docs/refs.md)" gba_suite)
if(XSPE_GBA_SUITE_GIVEN AND Python3_Interpreter_FOUND)
    add_test(NAME gba_suite COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_LIST_DIR}/suite.py
        $<TARGET_FILE:${XSPE_PREFIX}> ${XSPE_GBA_SUITE} ${CMAKE_CURRENT_BINARY_DIR}/gba-suite)
endif()
set(gba_t ${CMAKE_CURRENT_LIST_DIR})
find_program(XSPE_LLVM_MC llvm-mc)
find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
    message(STATUS "gba_boot, gba_devices, gba_eeprom, gba_eeprom_file, gba_bioscalls, gba_sound, gba_state, gba_rtc, "
        "gba_rec, gba_rec_same: not registered, they need llvm-mc and llvm-objcopy")
    return()
endif()
set(gba_out ${CMAKE_CURRENT_BINARY_DIR}/gba)
add_test(NAME gba_roms
    COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DSRC=${gba_t} -DOUT=${gba_out}
        "-DROMS=boot;devices;eeprom;bioscalls;sound;state;rtc;rec;recdata;mirror;waits;waitchange;links;irqline;bxpc;refill;idle" -P ${gba_t}/mkrom.cmake)
set_tests_properties(gba_roms PROPERTIES FIXTURES_SETUP gba_rom)
add_test(NAME gba_boot COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
    --peek 0x03000000 ${gba_out}/boot.gba)
set_tests_properties(gba_boot PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "cart: \"XSPEBOOTTEST\" code XSPE maker 01 version 0, 488 bytes.*SWIs 3, IRQs 3.*peek 03000000 E129F000\npeek 03000004 DEADBEEF\npeek 03000008 E25EF004\npeek 0300000C E3A02004\npeek 03000010 00000003\npeek 03000014 000013BA\npeek 03000018 00007F7F\npeek 0300001C 00001234\npeek 03000020 600D600D\npeek 03000024 000000AA")
add_test(NAME gba_devices COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
    --peek 0x03000000 ${gba_out}/devices.gba)
set_tests_properties(gba_devices PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 00001234\npeek 03000004 00004400\n.*peek 03000010 00000064\npeek 03000014 000000A0\npeek 03000018 00000001\npeek 0300001C 00000001\npeek 03000020 600D600D\n.*peek 03000040 11111111\npeek 03000044 22222222\npeek 03000048 33333333\npeek 0300004C 44444444\n.*peek 03000060 BEEFBEEF\npeek 03000064 BEEFBEEF\npeek 03000068 BEEFBEEF\npeek 0300006C BEEFBEEF\n.*peek 03000080 1234BEEF\n")
add_test(NAME gba_eeprom COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
    --peek 0x03000000 ${gba_out}/eeprom.gba)
set_tests_properties(gba_eeprom PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 01234567\npeek 03000004 89ABCDEF\npeek 03000008 000009B4\npeek 0300000C 00000000\n.*peek 03000020 600D600D")
add_test(NAME gba_eeprom_file COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DROM=${gba_out}/eeprom.gba
    -DFS=${gba_out}/eeprom-fs -P ${gba_t}/savefile.cmake)
set_tests_properties(gba_eeprom_file PROPERTIES FIXTURES_REQUIRED gba_rom)
# gba_save_whole: a save that cannot be written stays as it was (savewhole.cmake)
if(EXISTS /dev/full)
    add_test(NAME gba_save_whole COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
        -DROM=${gba_out}/eeprom.gba -DFS=${gba_out}/whole-fs -P ${gba_t}/savewhole.cmake)
    set_tests_properties(gba_save_whole PROPERTIES FIXTURES_REQUIRED gba_rom)
endif()
add_test(NAME gba_bioscalls COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 3
    --peek 0x03000000 ${gba_out}/bioscalls.gba)
set_tests_properties(gba_bioscalls PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 FFFFFFFD\npeek 03000004 00000001\npeek 03000008 00000003\npeek 0300000C 00000001\npeek 03000010 00000005\npeek 03000014 00000001\npeek 03000018 0000001F\npeek 0300001C 00002000\npeek 03000020 FFFFC000\npeek 03000024 00000170\npeek 03000028 BAAE187F\npeek 0300002C 20200202\npeek 03000030 41434241\npeek 03000034 42414342\npeek 03000038 00000043\n.*peek 03000040 5A5A5A5A\npeek 03000044 0079785A\npeek 03000048 04030201\npeek 0300004C FF000000\npeek 03000050 00000100\npeek 03000054 CAFEF00D\npeek 03000058 00008000\npeek 0300005C 00000000\n.*peek 0300007C 600D600D.*peek 03000090 11111110\npeek 03000094 A5A5A5A5\npeek 03000098 41414141\npeek 0300009C A5414141\npeek 030000A0 A5A54241\npeek 030000A4 A5A5A5A5\npeek 030000A8 5A5A5A5A\npeek 030000AC A5A5A55A\npeek 030000B0 A5A55A5A\npeek 030000B4 A5A5A5A5\npeek 030000B8 A5A50201\npeek 030000BC A5A5A5A5\npeek 030000C0 000041E7")
add_test(NAME gba_sound COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
    --peek 0x03000000 ${gba_out}/sound.gba)
set_tests_properties(gba_sound PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 00000081\npeek 03000004 00000080\npeek 03000008 00000081\npeek 0300000C 00000080\npeek 03000010 00000082\npeek 03000014 00000086\npeek 03000018 00000000\npeek 0300001C 00000000\npeek 03000020 00000005\npeek 03000024 600D600D")
find_program(XSPE_PYTHON3 python3)
if(XSPE_PYTHON3)
    # a save state brings the sound channels back, and one of another version is refused (state.s)
    add_test(NAME gba_state COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DIMAGE=${gba_out}/state.gba
        -DPEEK=0x03000000 -DON=00000082 -DOFF=00000080 -DPYTHON=${XSPE_PYTHON3} -DOUT=${gba_out}/state
        -P ${PROJECT_SOURCE_DIR}/tests/run/statesnd.cmake)
    set_tests_properties(gba_state PROPERTIES FIXTURES_REQUIRED gba_rom)
endif()
add_test(NAME gba_rtc COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 3
    --peek 0x03000000 ${gba_out}/rtc.gba)
set_tests_properties(gba_rtc PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 04010126\npeek 03000004 00000000\npeek 03000008 00000040\npeek 0300000C 00000001\n.*peek 03000020 600D600D")
add_test(NAME gba_mirror COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 3
    --peek 0x03000000 ${gba_out}/mirror.gba)
set_tests_properties(gba_mirror PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 4D495252\npeek 03000004 4D495252\npeek 03000008 4D495252\npeek 0300000C 00000000\npeek 03000010 00000080\npeek 03000014 600D600D")
add_test(NAME gba_bxpc COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 3
    --peek 0x03000000 ${gba_out}/bxpc.gba)
set_tests_properties(gba_bxpc PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 0000000A\npeek 03000004 00000001\npeek 03000008 0000000A\npeek 0300000C 00000002\npeek 03000010 00000000\npeek 03000014 600D600D")
add_test(NAME gba_irqline COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
    --peek 0x03000000 ${gba_out}/irqline.gba)
set_tests_properties(gba_irqline PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 00000001\npeek 03000004 00000000\npeek 03000008 00000000\npeek 0300000C 00000001\npeek 03000010 00000001\npeek 03000014 00000002\npeek 03000018 00000002\npeek 0300001C 00000003\npeek 03000020 600D600D")
add_test(NAME gba_idle COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --audio none --frames 10
    --peek 0x03000000 ${gba_out}/idle.gba)
set_tests_properties(gba_idle PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 0000000A\npeek 03000004 0000000A\npeek 03000008 0000000C\npeek 0300000C 0000000F\npeek 03000010 0000000B\npeek 03000014 00000009\npeek 03000018 [0-9A-F]+\npeek 0300001C 600D600D")
add_test(NAME gba_waits COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 3
    --peek 0x03000000 ${gba_out}/waits.gba)
set_tests_properties(gba_waits PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 C4E10C98\npeek 03000004 1688C44C\npeek 03000008 4A8B83B8\npeek 0300000C 5599FBD8\npeek 03000010 C4DB981E\npeek 03000014 C4E06760\npeek 03000018 3395E9C8\npeek 0300001C 33951790\npeek 03000020 00000043\npeek 03000024 00000028\npeek 03000028 0000002D\npeek 0300002C 00000049\npeek 03000030 00000059\npeek 03000034 00000079\npeek 03000038 00000049\npeek 0300003C 00000040\npeek 03000040 600D600D")
add_test(NAME gba_wait_change COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --audio none --frames 10
    --peek 0x03000000 ${gba_out}/waitchange.gba)
set_tests_properties(gba_wait_change PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "peek 03000000 00006978\npeek 03000004 00004E20\npeek 03000008 00004E20\npeek 0300000C 00006978\npeek 03000010 000055F0\npeek 03000014 00003E80\npeek 03000018 00004E20\npeek 0300001C 000059D8\npeek 03000020 [0-9A-F]+\npeek 03000024 00006978\npeek 03000028 [0-9A-F]+\npeek 0300002C 600D600D")
add_test(NAME gba_rec COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 10
    --peek 0x03000000 ${gba_out}/rec.gba)
set_tests_properties(gba_rec PROPERTIES FIXTURES_REQUIRED gba_rom
    PASS_REGULAR_EXPRESSION "run: flag commits made [0-9]+, left out \\(overwritten later in their block\\) [1-9][0-9]*\nrun: instructions emitted without their dead flags [1-9].*peek 03000000 A000001F\npeek 03000004 0000001F\npeek 03000008 00000000\npeek 0300000C 00000001\npeek 03000010 00000002\npeek 03000014 00000003\npeek 03000018 00000064\npeek 0300001C 00001356\npeek 03000020 600D600D\npeek 03000024 [0-9A-F]+\npeek 03000028 00000001\npeek 0300002C FFFFFFFC\npeek 03000030 00000001\npeek 03000034 00000078\npeek 03000038 00000001\npeek 0300003C 00000001")
if(XSPE_MACHINE_REC_PAIRS AND NOT XSPE_MACHINE_INTERP)
    set(gba_same_roms)
    foreach(rom boot devices eeprom bioscalls sound rtc rec recdata mirror waits waitchange links refill idle)
        list(APPEND gba_same_roms ${gba_out}/${rom}.gba)
    endforeach()
    add_test(NAME gba_rec_same COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DROMS=${gba_same_roms}"
        -DFRAMES=10 -P ${gba_t}/same.cmake)
    set_tests_properties(gba_rec_same PROPERTIES FIXTURES_REQUIRED gba_rom)
    add_test(NAME gba_rec_refill COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
        --log 1 --peek 0x03000000 ${gba_out}/refill.gba)
    set_tests_properties(gba_rec_refill PROPERTIES FIXTURES_REQUIRED gba_rom
        PASS_REGULAR_EXPRESSION "every block dropped for a store [1-9].*peek 03000000 00000050\npeek 03000004 600D6011")
    add_test(NAME gba_rec_trail COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DROMS=${gba_same_roms}"
        -DFRAMES=1 "-DARGS=--log;2" -P ${gba_t}/same.cmake)
    set_tests_properties(gba_rec_trail PROPERTIES FIXTURES_REQUIRED gba_rom)
    add_test(NAME gba_rec_lines COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 5
        --log 1 --peek 0x03000000 ${gba_out}/recdata.gba)
    set_tests_properties(gba_rec_lines PROPERTIES FIXTURES_REQUIRED gba_rom
        PASS_REGULAR_EXPRESSION "code lines stored to with blocks 1,.*peek 03000000 0000003C\npeek 03000004 00000002\npeek 03000008 0000003C\npeek 0300000C 600D600D")
    add_test(NAME gba_rec_links COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 5
        --log 1 --peek 0x03000000 ${gba_out}/recdata.gba)
    set_tests_properties(gba_rec_links PROPERTIES FIXTURES_REQUIRED gba_rom
        PASS_REGULAR_EXPRESSION "runs that went on through links [1-9][0-9]*, cells emptied for a dropped block [1-9].*peek 03000000 0000003C\npeek 03000004 00000002")
    add_test(NAME gba_rec_thumb COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 2
        --peek 0x03000000 ${gba_out}/links.gba)
    set_tests_properties(gba_rec_thumb PROPERTIES FIXTURES_REQUIRED gba_rom
        PASS_REGULAR_EXPRESSION "entered [0-9]?[0-9]?[0-9]?[0-9], .*peek 03000000 00002710\npeek 03000004 000000FA\npeek 03000008 00000032\npeek 0300000C 00000032\npeek 03000010 000000FA\npeek 03000014 00000032\npeek 03000018 00000032\npeek 0300001C 600D600D")
endif()
