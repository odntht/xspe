# SPDX-License-Identifier: GPL-3.0-or-later
# The N64 machine (src/sys/n64), in a build of it (XSPE_MACHINE=n64: its
# CPU accesses go through its memory map, src/isa/mips/bus.lisp): the
# hardware on hand-made cases (n64_dev; in an lle build n64_dev_lle, whose
# LLE-only cases differ), and the machine as a program, evaluated and
# lowered (n64_low, lower_n64_low); the run's stop at a refusal of the
# CPU's description (n64_refuse); an idle loop's turns counted at once
# against each one run (n64_idle); in an hle build, the graphics microcode
# in HLE on hand-made display lists (n64_gfx); the RSP on an SPU of a PS3
# (n64_rspspu); with host threads, the RSP on its own thread against the
# RSP in step (n64_rspthr, lower_n64_rspthr); without them, the RSP in
# turns with the CPU (lower_n64_rspturns).
if(XSPE_MACHINE STREQUAL "n64")
    set(n64_t ${CMAKE_CURRENT_LIST_DIR})
    set(n64_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_RDP} ${XSPE_N64})
    if(XSPE_MODE STREQUAL "lle")
        xspe_eval_test(n64_dev_lle ${n64_lisp} ${n64_t}/dev.lisp)
    else()
        xspe_eval_test(n64_dev ${n64_lisp} ${n64_t}/dev.lisp)
    endif()
    # the AI's buffers as a stream of the audio state to the reference host's ring (n64_audio): the frames
    # against the AI's interpolation before it
    xspe_eval_test(n64_audio ${n64_lisp} ${n64_t}/audio.lisp)
    # the save files at the boot, on a host that has none, has them, or cannot give them (saves.lisp)
    xspe_eval_test(n64_saves ${n64_lisp} ${n64_t}/saves.lisp)
    # every register of the MI, PI, SI, VI, AI and RI from its table, as the hand-written functions had it
    xspe_eval_test(n64_devregs ${n64_lisp} ${xspe_tests}/core/devsweep.lisp ${n64_t}/devregs.lisp)
    # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(n64_hidpad ${n64_lisp} ${XSPE_HID_PROVE} ${n64_t}/hidpad.lisp)
    # a save state with a picture the presenter's device holds alone (tests/run/gpustate.cmake, gpustate.s): the RDP
    # draws there in the raw presenters' builds (rdpgrv.lisp), and the Adreno's takes no shots yet
    if(TARGET ${XSPE_PREFIX} AND XSPE_RDP_GRV AND XSPE_GPU STREQUAL "amdgpu")
        find_program(XSPE_LLVM_MC llvm-mc)
        find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
        if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
            message(STATUS "n64_gpu_state: not registered, it needs llvm-mc and llvm-objcopy")
        else()
            add_test(NAME n64_gpu_state COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DASM=${n64_t}/gpustate.s
                -DTRIPLE=mips-unknown-unknown -DMCPU=mips3 "-DDREW=rdpgrv: draws [^\n]*by the card [1-9][^\n]*direct [1-9]"
                "-DDEVICE=present: on the amdgpu" "-DOFF=it does not draw on a GFX9 card yet"
                -DOUT=${CMAKE_CURRENT_BINARY_DIR}/n64_gpustate -P ${PROJECT_SOURCE_DIR}/tests/run/gpustate.cmake)
            set_tests_properties(n64_gpu_state PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 600)
        endif()
    endif()
    # the same path in a synth build (the OPL2's solver: tests/sys/n64/audsyn.lisp adds its switches): the AI's
    # PCM through the analysis to the chip's writes (n64_synth)
    xspe_eval_test(n64_synth ${XSPE_CORE} ${XSPE_BUILD_LISP} ${n64_t}/audsyn.lisp ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_RDP}
        ${XSPE_N64} ${n64_t}/synth.lisp)
    xspe_eval_test(n64_low ${n64_lisp} ${n64_t}/low.lisp ${n64_t}/run.lisp)
    xspe_lower_test(n64_low ${n64_lisp} ${n64_t}/low.lisp)
    if(NOT XSPE_MODE STREQUAL "lle")
        # an HLE build's refusal: an LLE build's pc is 64 bits
        xspe_eval_test(n64_refuse ${n64_lisp} ${n64_t}/refuse.lisp)
    endif()
    # host-neutral RDP -> core:grv 3D presenter: grv graphs, TMEM tile decode, swraster parity
    xspe_eval_test(n64_rdpgrv ${XSPE_CORE} ${XSPE_CORE_GRV} ${XSPE_BUILD_LISP} ${n64_t}/rdpgrvsw.lisp
        ${XSPE_LIB} ${XSPE_RDP} ${XSPE_PRESENT_SW} ${PROJECT_SOURCE_DIR}/src/sys/n64/rdpgrv.lisp
        ${PROJECT_SOURCE_DIR}/tests/isa/rdp/asm.lisp ${n64_t}/rdpgrv.lisp)
    # an idle loop's turns counted at once against each one run (src/sys/n64/loop.lisp, *IDLE-SKIP*): the same end
    xspe_eval_test(n64_idle ${n64_lisp} ${n64_t}/idle.lisp)
    if(XSPE_HLE AND XSPE_N64_GFX_HLE)
        # the graphics microcode in HLE (src/sys/n64/gfx) on hand-made display lists
        xspe_eval_test(n64_gfx ${n64_lisp} ${XSPE_GFX} ${n64_t}/gfx.lisp)
    endif()
    # the RSP on one of the PS3's SPUs (rspspu.lisp) with an LV2 of the test's own: a kit's second recompiler, its loop of
    # jobs and its programs, the link and the machine, against the RSP's own steps; and what is said where there is no SPU
    set(n64_rec ${PROJECT_SOURCE_DIR}/src/rec)
    set(n64_rspspu ${n64_lisp} ${XSPE_SPU} ${XSPE_ISEL_CORE} ${XSPE_ISEL_CELLVEC} ${PROJECT_SOURCE_DIR}/src/isel/guest-mips.lisp)
    list(REMOVE_DUPLICATES n64_rspspu)
    list(APPEND n64_rspspu --package-alias rec=rec-spu)
    foreach(f package emitspu spujobs spuguest genspu regmap rspspum hosts emit spurun vec space gen spurungen)
        list(APPEND n64_rspspu ${n64_rec}/${f}.lisp)
    endforeach()
    include(${PROJECT_SOURCE_DIR}/tools/lv2/lv2prog.cmake)
    xspe_lv2_lisp_host(n64_lv2_host ${PROJECT_SOURCE_DIR})
    xspe_eval_test(n64_rspspu ${n64_rspspu} ${PROJECT_SOURCE_DIR}/tests/rec/spukitplans.lisp ${n64_rec}/rspspu.lisp --package-alias-clear
        ${PROJECT_SOURCE_DIR}/src/run/package.lisp ${PROJECT_SOURCE_DIR}/src/run/hosts.lisp ${n64_lv2_host} ${PROJECT_SOURCE_DIR}/src/sys/n64/rspspu.lisp ${PROJECT_SOURCE_DIR}/tests/rec/rspstate.lisp ${n64_t}/rspspu.lisp)
    if(XSPE_THREADS_HOST)
        # the RSP on its own thread ends where the RSP in step ends (src/sys/n64/rspthr.lisp): evaluated, the
        # reference has no thread and says so; lowered, the RSP's thread runs
        xspe_eval_test(n64_rspthr ${n64_lisp} ${n64_t}/rspthr.lisp ${n64_t}/run.lisp)
        xspe_lower_test(n64_rspthr ${n64_lisp} ${n64_t}/rspthr.lisp)
        # the RSP's blocks on its thread (src/rec/n64x86.lisp) beside the VR4300's on the CPU's, the code region
        # cut so that they drop each other: the state of the RSP interpreted in step, a hundred times out of a
        # hundred (rsprec.lisp). Lowered only, with the kit's own recompiler and x86 selection (the blocks run)
        if(NOT XSPE_MACHINE_INTERP AND EXISTS ${PROJECT_SOURCE_DIR}/src/rec/n64.lisp)
            xspe_lower_test(n64_rsprec ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_RDP}
                ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${XSPE_N64} ${XSPE_REC}
                ${n64_t}/rspturns.lisp ${n64_t}/rsprec.lisp)
            # a hundred runs of a few hundred thousand PClocks: seconds; a lock that never comes ends it
            set_tests_properties(lower_n64_rsprec PROPERTIES TIMEOUT 600)
        endif()
    elseif(NOT XSPE_MACHINE_INTERP AND EXISTS ${PROJECT_SOURCE_DIR}/src/rec/n64.lisp)
        # a build without host threads is the one whose RSP always takes turns: rsprec.lisp's last part alone
        xspe_lower_test(n64_rspturns ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_RDP}
            ${XSPE_X86_BUILD} ${XSPE_ISEL_CORE} ${XSPE_ISEL_X86} ${XSPE_ISEL_MIPSX86} ${XSPE_N64} ${XSPE_REC}
            ${n64_t}/rspturns.lisp ${n64_t}/rspturnsrun.lisp)
    endif()
endif()

# a cartridge the user has (never in git): the binary boots it and runs
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
if(XSPE_MACHINE STREQUAL "n64")
    xspe_test_input(XSPE_TEST_N64_ROM FILEPATH "an N64 ROM image for the game runs gamerun_n64_rom and gamerun_n64_gfx" gamerun_n64_rom gamerun_n64_gfx)
endif()
if(XSPE_MACHINE STREQUAL "n64" AND TARGET ${XSPE_PREFIX} AND XSPE_TEST_N64_ROM_GIVEN
        AND XSPE_KIT_RUNS)
    add_custom_target(gamerun_n64_rom
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DROM=${XSPE_TEST_N64_ROM}" -DFRAMES=60
            -P ${CMAKE_CURRENT_LIST_DIR}/rom.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    # the graphics HLE against the RSP, task by task (a build with n64-gfx-check)
    if(XSPE_N64_GFX_CHECK)
        add_custom_target(gamerun_n64_gfx
            COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DROM=${XSPE_TEST_N64_ROM}" -DFRAMES=600
                -P ${CMAKE_CURRENT_LIST_DIR}/gfxrom.cmake
            DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    endif()
endif()
