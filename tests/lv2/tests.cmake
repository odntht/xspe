# SPDX-License-Identifier: GPL-3.0-or-later
# A kit's host side on a PS3 (tools/ctil/resolute/lv2, tools/lv2; docs/ps3-host.md).
# lv2_imports: the import table of the firmware modules' functions a C file declares: an entry a library, its
# functions' ids in the entry's order, a word and a stub for each. lv2_imports_unknown: a function that no library has
# stops the build.
set(lv2_imp ${PROJECT_SOURCE_DIR}/tools/isagen/core/package.lisp ${PROJECT_SOURCE_DIR}/tools/isagen/core/text.lisp
    ${PROJECT_SOURCE_DIR}/tools/lv2/lv2imp.lisp ${PROJECT_SOURCE_DIR}/src/sys/ps3/gen/funcs.lisp)
foreach(t imports unknown)
    set(name lv2_imports)
    if(t STREQUAL "unknown")
        set(name lv2_imports_unknown)
    endif()
    ctil_golden(${name} --eval ${CMAKE_CURRENT_LIST_DIR}/${t}.out ${lv2_imp})
    xspe_ctil_opts(TESTS ${name} OPTS --set callers=${CMAKE_CURRENT_LIST_DIR}/${t}.c)
endforeach()

# the tests' ctil: what they make with it is small and made in a moment, so no run of it is kept (tests/caches.cmake)
set(lv2_ctil -DCTIL=$<TARGET_FILE:ctil> -DRUN_CACHE=OFF)

# lv2_count: LV2_SC refuses a call with another number of arguments than src/os/lv2/svc.lisp declares, as it compiles
if(CMAKE_C_COMPILER_ID STREQUAL "Clang")
    add_test(NAME lv2_count COMMAND ${CMAKE_COMMAND} ${lv2_ctil} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_count.rsp
        -DCC=${CMAKE_C_COMPILER} -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_count
        -P ${CMAKE_CURRENT_LIST_DIR}/count.cmake)
endif()

find_program(XSPE_PYTHON3 python3)
if(XSPE_PYTHON3)
    # the packer (tools/lv2/lv2pack.py): a known program gives known bytes, and what is none is refused
    add_test(NAME lv2_pack COMMAND ${XSPE_PYTHON3} ${CMAKE_CURRENT_LIST_DIR}/pack.py
        ${PROJECT_SOURCE_DIR}/tools/lv2/lv2pack.py ${CMAKE_CURRENT_BINARY_DIR}/lv2_pack)
    # lv2_shape: what the linker script makes has the headers of a program that a console is known to run
    find_program(XSPE_LLD NAMES ld.lld ld.lld-23)
    if(CMAKE_C_COMPILER_ID STREQUAL "Clang" AND XSPE_LLD)
        add_test(NAME lv2_shape COMMAND ${CMAKE_COMMAND} ${lv2_ctil}
            -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_shape.rsp -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD}
            -DPYTHON=${XSPE_PYTHON3} -DSRC=${PROJECT_SOURCE_DIR} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_shape
            -P ${CMAKE_CURRENT_LIST_DIR}/shape.cmake)
    endif()
endif()

# lv2_first: the smallest program, made as the kit for LV2 is and run in this build's PS3 kit (first.cmake):
# registered in a build of the PS3 whose kit runs here, with clang and ld.lld.
include(${xspe_tests}/input.cmake)
include(${PROJECT_SOURCE_DIR}/tools/lv2/lv2prog.cmake)
xspe_lv2_lisp_host(xspe_lv2_lisp_host ${PROJECT_SOURCE_DIR})
find_program(XSPE_LLD NAMES ld.lld ld.lld-23)
if(XSPE_MACHINE STREQUAL "ps3" AND NOT XSPE_MODE STREQUAL "lle" AND TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS
        AND CMAKE_C_COMPILER_ID STREQUAL "Clang" AND XSPE_LLD)
    set(lv2_flash_given TRUE)
    if(XSPE_MODE STREQUAL "mle")
        # an mle kit runs the firmware's own liblv2
        xspe_test_input(XSPE_TEST_PS3_FLASH PATH "a PS3's dev_flash folder, of the user's own firmware" lv2_first
            lv2_memory lv2_clock lv2_math lv2_threads lv2_files lv2_args lv2_args_kept lv2_trap lv2_pads lv2_pads_lisp lv2_port lv2_sound lv2_blocks
            lv2_ahead lv2_round lv2_rename lv2_rename_cut lv2_spus lv2_fault lv2_fault_turns lv2_newcode lv2_code lv2_show lv2_draw lv2_whole lv2_texture lv2_screen lv2_path)
        set(lv2_flash_given ${XSPE_TEST_PS3_FLASH_GIVEN})
    endif()
    if(lv2_flash_given)
        add_test(NAME lv2_first
            COMMAND ${CMAKE_COMMAND} ${lv2_ctil} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_first.rsp
                -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD} -DSRC=${PROJECT_SOURCE_DIR} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DFLASH=${XSPE_TEST_PS3_FLASH} -DPYTHON=${XSPE_PYTHON3}
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_first -P ${xspe_tests}/lv2/first.cmake)
        set_tests_properties(lv2_first PROPERTIES TIMEOUT 200)
        # the core's groups (core.cmake), each a program that checks itself: guest memory, the clock, threads and
        # their locks, files, the options; and a trap, whose last words are in the log. pads: the input back end
        # against a console's side of its own; port: the sound's against a port of its own; sound: the sound itself, in
        # which every frame says its number; blocks: the sound of the machines that give it in blocks;
        # ahead: the same in a build with no wait, by a machine that runs ahead of the port;
        # rename: a file that takes another's place; rename_cut: the same, stopped after each step
        # newcode: a function written anew while two other threads call it, on host threads too
        # code: the recompiler's region (codelv2.c): code written, run, linked and written over
        # fault: what 327 takes, and an access that waits for its memory, the answers a console's (fault.console);
        # fault_turns: the same on the deterministic scheduler, whose other threads run inside the access
        set(lv2_core_args ${lv2_ctil} -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD}
            -DSRC=${PROJECT_SOURCE_DIR} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFLASH=${XSPE_TEST_PS3_FLASH})
        foreach(t memory clock math round threads files args args_kept trap pads port sound blocks ahead rename rename_cut fault fault_turns
                newcode code)
            set(name ${t})
            set(want "${t}: PASS")
            set(status 0)
            set(txt)
            set(defs)
            set(more)
            if(t STREQUAL "ahead")
                set(want "audio: a stereo port at 48000 Hz\naudio: the ring was full [^\n]+\nahead: PASS")
            endif()
            if(t STREQUAL "math")
                set(more -DMORE=lv2/mathlv2.c)
            endif()
            if(t STREQUAL "args")
                set(txt "# a comment\n--fs-root  /dev_hdd0/my saves  \r\n\n  a game.gba\n--saves\n")
                set(want "\\[--fs-root\\]\n\\[/dev_hdd0/my saves\\]\n\\[a game.gba\\]\n\\[--saves\\]\n-1234567890123\n0000BEEF\nan error's line\nkit: not on the LV2 host: save states\nargs: PASS")
            elseif(t STREQUAL "args_kept")
                # a kit that recompiles, asking about a constant in the place of its code: the interpreter's word is added
                set(name args)
                set(txt "--fs-root /dev_hdd0/x\na game.gba\n")
                set(want "kit: this system lets no program write code [^\n]+: --interp, [^\n]+\n(kit: [^\n]+\n)*\\[--fs-root\\]\n\\[/dev_hdd0/x\\]\n\\[a game.gba\\]\n\\[--interp\\]\n-1234567890123\n0000BEEF\nan error's line\nkit: not on the LV2 host: save states\nargs: PASS")
                set(defs -DLV2_CODE_ASKED=CTIL_NAME)
                set(more -DMORE=lv2/codelv2.c)
            elseif(t STREQUAL "files")
                set(want "kit: sys_fs_open \\(801\\) answered 80010012: [^\n]+/fs/t\nfiles: PASS")
            elseif(t STREQUAL "trap")
                set(want "kit: trap:\nkit: the index is out of range at a test\nkit: called from( [0-9A-F]+)+\nkit: after [0-9]+ ms")
                set(status 70)
            elseif(t STREQUAL "rename_cut")
                set(name rename)
                set(want "rename, cut: PASS")
                set(defs -DLV2_CUT -include cut.h)
            elseif(t MATCHES "^fault")
                set(name fault)
                set(want "probe: OK  LET IT GO ON, 57\nprobe: OK  IT WENT ON, AND THE WORD IS THERE\nprobe: DONE[^\n]+\nfault: DONE")
                set(defs -DPROBE_WAIT_MS=0u -DCTIL_WINDOW_LV2)
                set(more -DMORE=lv2/scrlv2.c$<SEMICOLON>window/winlv2.c$<SEMICOLON>window/lv2rsx.c
                    -DSAID=${CMAKE_CURRENT_LIST_DIR}/fault.console)
                if(t STREQUAL "fault")
                    list(APPEND more -DREAL=ON)
                endif()
            elseif(t STREQUAL "newcode")
                set(more -DHOST=5)
            elseif(t STREQUAL "code")
                set(more -DMORE=lv2/codelv2.c)
            elseif(t STREQUAL "pads")
                set(defs -UCTIL_INPUT_NONE)
            elseif(t MATCHES "^(port|sound|blocks|ahead)$")
                set(defs -UCTIL_AUDIO_NONE -DCTIL_AUDIO_LV2_AUDIO)
                if(t STREQUAL "sound")
                    set(more -DMORE=lv2/audlv2.c -DSOUND=adcd70fc5dd57a8177ed766d6a5a58f0a0e3ba5d5bb2d658e93622ae2f0f7ff3)
                elseif(t STREQUAL "blocks")
                    set(more -DMORE=lv2/audlv2.c -DSOUND=0c4a3a4abb30840b96f06c43b0e66ac50e7de4200c4bf574188c3fbb2a8d7066)
                endif()
            endif()
            add_test(NAME lv2_${t}
                COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_${t}.rsp -DNAME=${name}
                    "-DTXT=${txt}" "-DWANT=${want}" -DSTATUS=${status} "-DDEFS=${defs}" ${more}
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_${t}
                    -P ${xspe_tests}/lv2/core.cmake)
            set_tests_properties(lv2_${t} PROPERTIES TIMEOUT 200)
        endforeach()
        # lv2_spawn: two programs that start each other (spawn.cmake); hle's sysPrxForUser says which is to start
        if(XSPE_MODE STREQUAL "hle")
            add_test(NAME lv2_spawn
                COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_spawn.rsp
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_spawn -P ${xspe_tests}/lv2/spawn.cmake)
            set_tests_properties(lv2_spawn PROPERTIES TIMEOUT 400)
            # lv2_menu: a menu that starts a program by the host function of the front ends, and that one's end
            add_test(NAME lv2_menu
                COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_menu.rsp
                    "-DLISP=${XSPE_CORE};${XSPE_LIB};${xspe_lv2_lisp_host};${CMAKE_CURRENT_LIST_DIR}/fileshost.lisp"
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_menu -P ${xspe_tests}/lv2/menu.cmake)
            set_tests_properties(lv2_menu PROPERTIES TIMEOUT 200)
        endif()
        # lv2_spus: chains and rings of SPUs that write into each other's local store as they start (spus.cmake)
        add_test(NAME lv2_spus
            COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_spus.rsp
                "-DSPU=${XSPE_CORE};${XSPE_SPU}" -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_spus -P ${xspe_tests}/lv2/spus.cmake)
        set_tests_properties(lv2_spus PROPERTIES TIMEOUT 400)
        # lv2_sputrip: an SPU that takes jobs by the mailbox, by a signal and by a line of main memory: DMA, lanes, DMA
        add_test(NAME lv2_sputrip
            COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_sputrip.rsp -DNAME=sputrip
                "-DWANT=sputrip: PASS" -DSTATUS=0 -DHOST=2 "-DSPU=${XSPE_CORE};${XSPE_SPU}"
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_sputrip -P ${xspe_tests}/lv2/core.cmake)
        set_tests_properties(lv2_sputrip PROPERTIES TIMEOUT 400)
        # lv2_files_lisp: the same program with the host files in Lisp over LV2's calls (XSPE_LV2_LISP_HOST's)
        add_test(NAME lv2_files_lisp
            COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_files_lisp.rsp -DNAME=files
                "-DWANT=kit: sys_fs_open \\(801\\) answered 80010012: [^\n]+/fs/t\nkit: sys_fs_open \\(801\\) answered 80010006: [^\n]+/made/new.txt\nkit: sys_fs_opendir \\(805\\) answered 8001002E: [^\n]+/fs/u/z\nfiles: PASS" -DSTATUS=0
                "-DLISP=${XSPE_CORE};${XSPE_LIB};${xspe_lv2_lisp_host};${CMAKE_CURRENT_LIST_DIR}/fileshost.lisp"
                -DHOSTDEF=-DCTIL_LV2_LISP_HOST -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_files_lisp
                -P ${xspe_tests}/lv2/core.cmake)
        set_tests_properties(lv2_files_lisp PROPERTIES TIMEOUT 200)
        # lv2_pads_lisp: the pads' program with the stop signal in Lisp, as a kit has it: the C sets it, the Lisp reads it
        add_test(NAME lv2_pads_lisp
            COMMAND ${CMAKE_COMMAND} ${lv2_core_args} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_pads_lisp.rsp -DNAME=pads
                "-DWANT=pads: PASS" -DSTATUS=0 -DDEFS=-UCTIL_INPUT_NONE -DHOST_H=ON
                "-DLISP=${XSPE_CORE};${PROJECT_SOURCE_DIR}/src/hostisa/body.lisp;${PROJECT_SOURCE_DIR}/src/hostisa/platform/lv2body.lisp;${CMAKE_CURRENT_LIST_DIR}/padshost.lisp"
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_pads_lisp -P ${xspe_tests}/lv2/core.cmake)
        set_tests_properties(lv2_pads_lisp PROPERTIES TIMEOUT 200)
        # lv2_show: the window, its pictures the frames of the kit (show.cmake)
        if(XSPE_GPU STREQUAL "vk")
            add_test(NAME lv2_show
                COMMAND ${CMAKE_COMMAND} ${lv2_ctil} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_show.rsp
                    -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD} -DSRC=${PROJECT_SOURCE_DIR}
                    -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFLASH=${XSPE_TEST_PS3_FLASH}
                    -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_show -P ${xspe_tests}/lv2/show.cmake)
            set_tests_properties(lv2_show PROPERTIES TIMEOUT 200)
        elseif(XSPE_GPU STREQUAL "sw")
            # programs that give the RSX draws of their own, made by grv's back end for it (tests/isel/tests.cmake has its
            # plans), drawn by the software rasterizer. lv2_draw: two triangles, whose pixels the program counts.
            # lv2_whole: sums, products and comparisons in the fragment program's floats, their exact bits
            # lv2_texture: kills and texture samples, each pixel against the texture
            # lv2_screen: a machine's whole screen from its own rules (src/isa/mc6847), each pixel against the processor's
            set(lv2_screen_more ${XSPE_MC6847} ${XSPE_PIXEL_SEARCH} ${PROJECT_SOURCE_DIR}/src/core/grvwhole.lisp)
            set(lv2_screen_lisp ${XSPE_CORE} ${XSPE_MC6847} ${CMAKE_CURRENT_LIST_DIR}/screenhost.lisp)
            # lv2_path: vertex arrays, indices, constants, blending and depth, and whose colour a flat primitive has
            foreach(t draw whole texture path screen)
                add_test(NAME lv2_${t}
                    COMMAND ${CMAKE_COMMAND} ${lv2_ctil} -DCTIL_OPTS=@${xspe_ctil_optdir}/lv2_${t}.rsp
                        -DCC=${CMAKE_C_COMPILER} -DLLD=${XSPE_LLD} -DSRC=${PROJECT_SOURCE_DIR}
                        -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFLASH=${XSPE_TEST_PS3_FLASH}
                        "-DRSX=${grvrsx_plans_in};${PROJECT_SOURCE_DIR}/src/isel/grvrsx.lisp;${grvrsx_plans};${lv2_${t}_more}"
                        "-DLISP=${lv2_${t}_lisp}"
                        -DNAME=${t} -DOUT=${CMAKE_CURRENT_BINARY_DIR}/lv2_${t} -P ${xspe_tests}/lv2/draw.cmake)
                set_tests_properties(lv2_${t} PROPERTIES TIMEOUT 200 LABELS build:grvrsx_plans)
            endforeach()
        endif()
    endif()
endif()
