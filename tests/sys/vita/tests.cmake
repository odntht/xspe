# SPDX-License-Identifier: GPL-3.0-or-later
# The PS Vita (src/sys/vita), in a build of it (XSPE_MACHINE=vita): the emulator binary on
# - vita_load: a game made from this directory's assembly (mkfix.cmake: llvm-mc, ld.lld, vitapack.c; no game
#   content): the update's eboot over the game's, a SELF with a compressed segment, a relocatable module as a plain
#   ELF; its imports bound to the module (two functions, a variable), the HLE and an unknown NID; the SCE relocations
#   (ABS32 in both segments, a Thumb MOVW/MOVT pair, read back with --peek); both module_starts run, the program
#   prints a line it formatted with sceClibSnprintf (variadic arguments in registers and on the stack) and exits
#   with the sum it computed through the imports (0x11240). Without llvm-mc or ld.lld it is not added.
# - vita_rec_counts, in a build with the recompiler: vita_load's game, its summary's counts of the instructions
#   blocks ran and of those run natively, neither 0.
# - vita_gxm: gxm.s (our own Thumb code and GXP programs) draws four scenes through SceGxm and its display queue
#   (a flat triangle; then a quad sampling an 8 x 8 swizzled texture over it; then a quad over the triangle whose
#   program reads its pixel's colour and swaps red and blue; then a triangle and a quad that cross in depth, with
#   a depth buffer and the depth test LESS), run headless on the device: the four frames' hashes (--frame-hashes)
#   and the exit status 0x6D. Skipped with no Vulkan device. Its programs hold USSE code
#   (VMOV, LIMM, SMP), translated by src/isel/ussegrv.lisp -> grvspv.lisp. The frames were looked at: the triangle
#   (255, 128, 64) over (48, 517)-(912, 517)-(480, 28); the quad over (240, 136)-(720, 408), texel (x, y) in the
#   cell x from the left, y from the bottom (v = 0 at NDC y = -0.5, the default viewport's flip); the third
#   frame (64, 128, 255) where the quad is over the triangle, black where it is over black; the fourth frame
#   the triangle (255, 128, 64) where it is nearer (its left), the quad (64, 128, 255) where it is (its right).
#   The same hashes on the GT 1030 and on lavapipe: every colour is exact as a byte.
# - vita_gxm_write_back: the same; each scene's colour surface is written back to guest memory at the scene's end,
#   as the console's GPU stores its tiles: the fourth scene's, read with --peek on its row 300 from x 448, holds 32
#   pixels of the triangle (where it is nearer) and then 32 of the quad, the depth test's result in memory.
# - vita_gxm_split: the same with the upload buffer in eight allocations (--vk-upload-chunk 32).
# - vita_gxm_depth0: the same with the depth transform in the vertex program (form 0): --vk-off turns
#   VK_EXT_depth_clip_control off, which form 1 needs (vita_gxm takes the cheapest form the device takes, form 1
#   where it has the extension). The fourth scene's depth test shows that both forms give the same depths.
# - vita_gxm_no_local_read: the same with the pixel's colour not read in place (--vk-off VK_KHR_dynamic_rendering_
#   local_read): the third program is refused (why 33) and the third frame is the first.
# - vita_gxm_no_push: the same with VK_KHR_push_descriptor off (--vk-off): the planner takes the other plan of
#   the gfx DESCRIPTOR op (src/isa/vk/sampler.lisp: a set of the frame's pool, written and bound), the texture and
#   the colour read in place included: the same frames.
# - gamerun_vita_game (a game run, not a test: docs/tests.md): a game the user has (XSPE_TEST_VITA_GAME: its
#   folder, ux0:app/<title ID>, its update beside it), run for a few million instructions: the loader's counts and
#   image hash as tests/sys/vita/game.txt has them for LittleBigPlanet (PCSA00017 with its update 1.22).
#   Registered when XSPE_TEST_VITA_GAME is given.
# The committed NID table (src/sys/vita/gen/nid.lisp) against a fresh run of its generator on the ScarletNX tree
# XSPE_SCARLETNX_DIR names: vita_nid_regen (XSPE_REGEN, tools/isagen/sources.cmake); in any build
# vita_hookdecl: the syntax check of the HLE declarations (tests/os/orbis/hookdecl.cmake): every file of the
# machine read and expanded by ctil with no kit, and the declarations that tools/ipclist collects all in ctil's table;
# and core's AAPCS32 layout gives each function of the NID table the places tools/isagen/vnidgen.lisp gave (hooklay.lisp)
if(XSPE_MACHINE STREQUAL "vita")
    find_program(XSPE_PYTHON3 python3)
    # the machine's files without the recompiler's, whose plans are searched as they load
    set(vt_hookdecl_in ${XSPE_LISP})
    list(FILTER vt_hookdecl_in EXCLUDE REGEX "/(src|gen)/rec/|/src/isel/(a32x86|recplans|guest-a32|x86vec|synth|stoke|search|egraph)")
    add_test(NAME vita_hookdecl
        COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/vita_hookdecl.rsp -DPYTHON=${XSPE_PYTHON3}
            -DIPCLIST=${PROJECT_SOURCE_DIR}/tools/ipclist/ipclist.py -DDIR=${PROJECT_SOURCE_DIR}/src/sys/vita/hle
            "-DINPUT=${vt_hookdecl_in};${PROJECT_SOURCE_DIR}/tests/os/orbis/hookdecl.lisp;${CMAKE_CURRENT_LIST_DIR}/hooklay.lisp"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR} -P ${PROJECT_SOURCE_DIR}/tests/os/orbis/hookdecl.cmake)
    set_tests_properties(vita_hookdecl PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(vita_hidpad ${vt_hookdecl_in} ${XSPE_HID_PROVE} ${CMAKE_CURRENT_LIST_DIR}/hidpad.lisp)
    # SceAudiodec's decoders opened again after a state load, as they were made (audiodec.lisp)
    xspe_eval_test(vita_audiodec ${vt_hookdecl_in} ${CMAKE_CURRENT_LIST_DIR}/audiodec.lisp)
endif()
if(NOT XSPE_MACHINE STREQUAL "vita" OR NOT TARGET ${XSPE_PREFIX})
    return()
endif()
set(vt_t ${CMAKE_CURRENT_LIST_DIR})
find_program(XSPE_LLVM_MC llvm-mc)
find_program(XSPE_LD_LLD ld.lld)
if(XSPE_LLVM_MC AND XSPE_LD_LLD)
    set(vt_out ${CMAKE_CURRENT_BINARY_DIR}/vita)
    add_test(NAME vita_fixtures
        COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DLD=${XSPE_LD_LLD} -DCC=${CMAKE_C_COMPILER}
            -DSRC=${vt_t} -DOUT=${vt_out} -P ${vt_t}/mkfix.cmake)
    set_tests_properties(vita_fixtures PROPERTIES FIXTURES_SETUP vita_fix)
    # a ";" would split the pattern into patterns any one of which passes: "." stands for it
    set(vt_load_pass "2 modules, 5 exports, 13 relocations. imports: 2 from modules, 3 HLE, 1 unknown \\(1 functions\\). variables: 1 from modules, 0 HLE, 0 unknown.*unknown SceNope::NID DEADBEEF.*vita_load: \\[abc -42 0001f z  \\|\\].*the program exited \\(00011240\\).*peek 71001000 00001234\npeek 71001004 00000007\npeek 71001008 71000005")
    add_test(NAME vita_load COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --insns 1M
        --peek 0x71001000 ${vt_out}/app/TEST00001)
    set_tests_properties(vita_load PROPERTIES FIXTURES_REQUIRED vita_fix PASS_REGULAR_EXPRESSION "${vt_load_pass}")
    # vita_rec_counts, in a build with the recompiler (the default; not with -DXSPE_MACHINE_INTERP=ON): vita_load's
    # run says how many guest instructions its blocks ran, 66, and how many of them natively: all but its PUSH and
    # POP, which have no plan, its two B<c>.W included; vita_interp: the same run with --interp runs no
    # block, and its program ends as vita_load's
    if(NOT XSPE_MACHINE_INTERP)
        add_test(NAME vita_rec_counts COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
            --insns 1M ${vt_out}/app/TEST00001)
        set_tests_properties(vita_rec_counts PROPERTIES FIXTURES_REQUIRED vita_fix
            PASS_REGULAR_EXPRESSION "run: instructions in blocks 66, native 64\n")
        add_test(NAME vita_interp COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --interp
            --insns 1M --peek 0x71001000 ${vt_out}/app/TEST00001)
        set_tests_properties(vita_interp PROPERTIES FIXTURES_REQUIRED vita_fix
            PASS_REGULAR_EXPRESSION "^run: machine vita, mode [a-z]+; cpu interpreted [(]--interp[)];.*the program exited \\(00011240\\).*run: blocks 0, entered 0, native 0, interpreted 0\nrun: instructions in blocks 0, native 0\n.*peek 71001000 00001234\npeek 71001004 00000007\npeek 71001008 71000005")
    endif()
    # vita_vpk: vita_load's game as a VPK (mkfix.cmake: stored members, a folder, a deflated param.sfo), installed
    # into its memory card's ux0:app/TEST00004 (emptied by vita_fixtures), then run as vita_load is; vita_vpk_again:
    # run again, nothing written (each file there has its member's size and CRC-32)
    add_test(NAME vita_vpk COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --insns 1M
        --peek 0x71001000 --fs-root ${vt_out}/vpkfs ${vt_out}/vpk/TEST00004.vpk)
    set_tests_properties(vita_vpk PROPERTIES FIXTURES_REQUIRED vita_fix FIXTURES_SETUP vita_vpk_fs
        PASS_REGULAR_EXPRESSION "TEST00004.vpk installed into ux0:app/TEST00004: 4 members, 3 files written, 0 there already as the VPK has them\nvita: game TEST00004 at /vita/ux0/app/TEST00004\n.*${vt_load_pass}")
    add_test(NAME vita_vpk_again COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --insns 1M
        --peek 0x71001000 --fs-root ${vt_out}/vpkfs ${vt_out}/vpk/TEST00004.vpk)
    set_tests_properties(vita_vpk_again PROPERTIES FIXTURES_REQUIRED "vita_fix;vita_vpk_fs"
        PASS_REGULAR_EXPRESSION "TEST00004.vpk installed into ux0:app/TEST00004: 4 members, 0 files written, 3 there already as the VPK has them\n.*${vt_load_pass}")
    # vita_vpk_out: a VPK with a member ../evil.bin, refused before a member is written; vita_vpk_crc: eboot.bin's
    # CRC-32 written wrong, refused with both values; vita_vpk_update: --update refused with a VPK
    add_test(NAME vita_vpk_out COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DVPK=${vt_out}/vpk/out.vpk
        -DFS=${vt_out}/vpkfs-out -DNONE=${vt_out}/vpkfs-out/vita/ux0/app/TEST00004
        "-DPASS=out.vpk: member \\.\\./evil\\.bin names a file outside the game's folder" -P ${vt_t}/vpkout.cmake)
    set_tests_properties(vita_vpk_out PROPERTIES FIXTURES_REQUIRED vita_fix)
    add_test(NAME vita_vpk_crc COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --insns 1M
        --fs-root ${vt_out}/vpkfs-crc ${vt_out}/vpk/crc.vpk)
    set_tests_properties(vita_vpk_crc PROPERTIES FIXTURES_REQUIRED vita_fix
        PASS_REGULAR_EXPRESSION "crc.vpk: member eboot.bin's CRC-32 is [0-9A-F]+, its entry gives [0-9A-F]+\n")
    add_test(NAME vita_vpk_update COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --insns 1M
        --update ${vt_out}/patch/TEST00001 ${vt_out}/vpk/TEST00004.vpk)
    set_tests_properties(vita_vpk_update PROPERTIES FIXTURES_REQUIRED vita_fix
        PASS_REGULAR_EXPRESSION "vita: --update [^\n]*/patch/TEST00001 with the VPK [^\n]*/TEST00004.vpk: a VPK's game is installed into ux0:app/<title ID>, and its update is looked for at ux0:patch/<title ID>, not in a host folder")
    add_test(NAME vita_gxm COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --deterministic --insns 50M
        --frame-hashes ${vt_out}/app/TEST00003)
    set_tests_properties(vita_gxm PROPERTIES FIXTURES_REQUIRED vita_fix RUN_SERIAL TRUE
        SKIP_REGULAR_EXPRESSION "run: no presenter"
        PASS_REGULAR_EXPRESSION "frame 2 shown 1 hash CBA23C303AFD73C5\nframe 3 shown 2 hash 5DAB4A8023561CC5\nframe 4 shown 3 hash 14DD7CA721AE67C5\nframe 5 shown 4 hash 113A8FC35AD72AC5\n.*the program exited \\(0000006D\\)")
    # each scene's colour surface written back at its end: the fourth's (90600000h), row 300 from x 448, holds 32
    # pixels of the triangle where it is nearer, then 32 of the quad
    string(REPEAT "peek [0-9A-F]+ FF4080FF\n" 31 vt_wb_tri)
    string(REPEAT "peek [0-9A-F]+ FFFF8040\n" 32 vt_wb_quad)
    add_test(NAME vita_gxm_write_back COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --deterministic --insns 50M
        --peek 0x90719B00 ${vt_out}/app/TEST00003)
    set_tests_properties(vita_gxm_write_back PROPERTIES FIXTURES_REQUIRED vita_fix RUN_SERIAL TRUE
        SKIP_REGULAR_EXPRESSION "run: no presenter"
        PASS_REGULAR_EXPRESSION "written back 4 \\(not: 0\\).*peek 90719B00 FF4080FF\n${vt_wb_tri}${vt_wb_quad}")
    add_test(NAME vita_gxm_no_local_read COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --deterministic --insns 50M
        --frame-hashes --vk-off VK_KHR_dynamic_rendering_local_read ${vt_out}/app/TEST00003)
    set_tests_properties(vita_gxm_no_local_read PROPERTIES FIXTURES_REQUIRED vita_fix RUN_SERIAL TRUE
        SKIP_REGULAR_EXPRESSION "run: no presenter"
        PASS_REGULAR_EXPRESSION "is not translated \\(33: it reads its pixel's colour, which.*frame 2 shown 1 hash CBA23C303AFD73C5\nframe 3 shown 2 hash 5DAB4A8023561CC5\nframe 4 shown 3 hash CBA23C303AFD73C5\nframe 5 shown 4 hash 113A8FC35AD72AC5\n")
    add_test(NAME vita_gxm_depth0 COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --deterministic --insns 50M
        --frame-hashes --vk-off VK_EXT_depth_clip_control ${vt_out}/app/TEST00003)
    set_tests_properties(vita_gxm_depth0 PROPERTIES FIXTURES_REQUIRED vita_fix RUN_SERIAL TRUE
        SKIP_REGULAR_EXPRESSION "run: no presenter"
        PASS_REGULAR_EXPRESSION "the depth transform in the vertex program \\(form 0.*frame 2 shown 1 hash CBA23C303AFD73C5\nframe 3 shown 2 hash 5DAB4A8023561CC5\nframe 4 shown 3 hash 14DD7CA721AE67C5\nframe 5 shown 4 hash 113A8FC35AD72AC5\n")
    add_test(NAME vita_gxm_no_push COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --deterministic --insns 50M
        --frame-hashes --vk-off VK_KHR_push_descriptor ${vt_out}/app/TEST00003)
    set_tests_properties(vita_gxm_no_push PROPERTIES FIXTURES_REQUIRED vita_fix RUN_SERIAL TRUE
        SKIP_REGULAR_EXPRESSION "run: no presenter"
        PASS_REGULAR_EXPRESSION "VK_KHR_push_descriptor off \\(--vk-off\\).*frame 2 shown 1 hash CBA23C303AFD73C5\nframe 3 shown 2 hash 5DAB4A8023561CC5\nframe 4 shown 3 hash 14DD7CA721AE67C5\nframe 5 shown 4 hash 113A8FC35AD72AC5\n.*the program exited \\(0000006D\\)")
    # vita_gxm_split: the same with the upload buffer in eight allocations (--vk-upload-chunk 32,
    # tools/ctil/resolute/vulkan/present.c's make_upload): the same frames
    add_test(NAME vita_gxm_split COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --deterministic --insns 50M
        --frame-hashes --vk-upload-chunk 32 ${vt_out}/app/TEST00003)
    set_tests_properties(vita_gxm_split PROPERTIES FIXTURES_REQUIRED vita_fix RUN_SERIAL TRUE
        SKIP_REGULAR_EXPRESSION "run: no presenter"
        PASS_REGULAR_EXPRESSION "the upload buffer is 8 allocations of 32 MB.*frame 2 shown 1 hash CBA23C303AFD73C5\nframe 3 shown 2 hash 5DAB4A8023561CC5\nframe 4 shown 3 hash 14DD7CA721AE67C5\nframe 5 shown 4 hash 113A8FC35AD72AC5\n.*the program exited \\(0000006D\\)")
    # vita_sys: sys.s calls the HLE's functions from a table and prints each result (tests/sys/vita/sys.txt holds
    # the lines, in order; sys.pad the pad script, tropconf.sfm its trophy set; its memory card emptied by
    # vita_fixtures): SceSysmem (a memory block past its image's 16 MiB .bss: at 0x82100000, not over it), the ttys, SceFiber, SceTouch, SceMotion, SceCtrl, SceNpTrophy, SceAppUtil, SceSysmodule, SceCommonDialog.
    # A line that ends in a space takes any value (audiodec.mp3: 0 with FFmpeg in the build, API_FAIL without)
    file(READ ${vt_t}/sys.txt vt_sys)
    string(STRIP "${vt_sys}" vt_sys)
    string(REGEX REPLACE "([][+.*?()^$|\\\\])" "\\\\\\1" vt_sys "${vt_sys}")
    string(REPLACE " \n" " [^\n]*\n" vt_sys "${vt_sys}")
    string(REPLACE "\n" "\n.*" vt_sys "${vt_sys}")
    add_test(NAME vita_sys COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --insns 20M
        --pad-script ${vt_t}/sys.pad --fs-root ${vt_out}/fs ${vt_out}/app/TEST00002)
    set_tests_properties(vita_sys PROPERTIES FIXTURES_REQUIRED vita_fix
        PASS_REGULAR_EXPRESSION "${vt_sys}.*the program exited \\(00000000\\)")
endif()
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
xspe_test_input(XSPE_TEST_VITA_GAME PATH
    "a Vita game's folder (ux0:app/<title ID>, its update at ../../patch/<title ID>) for the game runs gamerun_vita_game and gamerun_vita_game_gxm"
    gamerun_vita_game gamerun_vita_game_gxm)
if(XSPE_TEST_VITA_GAME_GIVEN)
    file(READ ${vt_t}/game.txt vt_game)
    string(STRIP "${vt_game}" vt_game)
    add_custom_target(gamerun_vita_game
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DGAME=${XSPE_TEST_VITA_GAME}"
            "-DARGS=--headless --no-gpu --deterministic --insns 5M" "-DPASS=${vt_game}" -P ${vt_t}/game.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    # gamerun_vita_game_gxm: the same game, headless with the GPU, 8000M instructions (its epilepsy warning,
    # whose text programs read their pixel's colour): its draws through SceGxm and the presenter, none skipped,
    # no program failed, frames shown by its display queue (counts only: no frame of a game is kept). On the
    # GT 1030, from an empty file system (--deterministic's own, the maintainer's answer D (a)): 634 draws,
    # 6 modules, 139 frames, 9054356315 instructions (at 1500M only 36 draws, all clears of black); the counts
    # are not compared exactly
    add_custom_target(gamerun_vita_game_gxm
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DGAME=${XSPE_TEST_VITA_GAME}"
            "-DARGS=--headless --deterministic --insns 8000M"
            "-DPASS=gxmvk: draws [1-9][0-9][0-9]+, skipped 0 \\(.*modules [0-9]+ made 0 failed.*frame buffers set [0-9]+, shown [1-9][0-9]+"
            -P ${vt_t}/game.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
endif()
