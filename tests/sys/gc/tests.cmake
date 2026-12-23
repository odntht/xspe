# SPDX-License-Identifier: GPL-3.0-or-later
# The GameCube machine (src/sys/gc), in a build of it (XSPE_MACHINE=gc: its CPU's accesses go
# through its memory map, src/isa/ppc/bus.lisp): the devices on hand-made cases (gc_dev), and the
# machine as a program, evaluated and lowered (gc_low, lower_gc_low): a DOL of ours boots as the
# IPL leaves one, draws its XFB and takes the VI's and the decrementer's interrupts.
if(XSPE_MACHINE STREQUAL "gc")
    set(gc_t ${CMAKE_CURRENT_LIST_DIR})
    set(gc_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_PPC_MACHINE} ${XSPE_GX} ${XSPE_GCDSP} ${XSPE_GC})
    xspe_eval_test(gc_dev ${gc_lisp} ${gc_t}/dev.lisp)
    xspe_eval_test(gc_dsp_aidma ${gc_lisp} ${gc_t}/dsp_aidma.lisp)
    xspe_eval_test(gc_dsp_mb ${gc_lisp} ${gc_t}/dsp_mb.lisp)
    xspe_eval_test(gc_dsp_ucode ${gc_lisp} ${gc_t}/dsp_ucode.lisp)
    xspe_eval_test(gc_dsp_cp_stall ${gc_lisp} ${gc_t}/dsp_cp_stall.lisp)
    xspe_eval_test(gc_dsp_lle ${gc_lisp} ${gc_t}/dsp_lle.lisp)
    xspe_eval_test(gc_dsp_accel ${gc_lisp} ${gc_t}/dsp_accel.lisp)
    xspe_eval_test(gc_aram_dma ${gc_lisp} ${gc_t}/aram_dma.lisp)
    xspe_eval_test(gc_ownmem ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/lib/win1g.lisp ${XSPE_LIB}
        ${XSPE_PPC_MACHINE} ${XSPE_GX} ${XSPE_GCDSP} ${XSPE_GC} ${gc_t}/ownmem.lisp)
    xspe_eval_test(gc_statever ${gc_lisp} ${XSPE_SPIRV} ${XSPE_VK} ${XSPE_PRESENT} ${XSPE_RUN}
        ${PROJECT_SOURCE_DIR}/src/sys/gc/show.lisp ${PROJECT_SOURCE_DIR}/src/sys/gc/gpugen.lisp
        ${PROJECT_SOURCE_DIR}/src/sys/gc/main.lisp ${gc_t}/statever.lisp)
    xspe_eval_test(gc_si_exi ${gc_lisp} ${gc_t}/si_exi.lisp)
    xspe_eval_test(gc_si_poll ${gc_lisp} ${gc_t}/si_poll.lisp)
    xspe_eval_test(gc_pi_fifo ${gc_lisp} ${gc_t}/pi_fifo.lisp)
    xspe_eval_test(gc_bus_mmio ${gc_lisp} ${gc_t}/bus_mmio.lisp)
    xspe_eval_test(gc_vi_pi ${gc_lisp} ${gc_t}/vi_pi.lisp)
    xspe_eval_test(gc_gx_pe_irq ${gc_lisp} ${gc_t}/gx_pe_irq.lisp)
    xspe_eval_test(gc_gx_wg ${gc_lisp} ${gc_t}/gx_wg.lisp)
    xspe_eval_test(gc_cp_fifo ${gc_lisp} ${gc_t}/cp_fifo.lisp)
    xspe_eval_test(gc_cp_vi_copy_fixes ${gc_lisp} ${gc_t}/cp_vi_copy_fixes.lisp)
    xspe_eval_test(gc_mi_prot ${gc_lisp} ${gc_t}/mi_prot.lisp)
    xspe_eval_test(gc_di_irq ${gc_lisp} ${gc_t}/di_irq.lisp)
    xspe_eval_test(gc_ai_irq ${gc_lisp} ${gc_t}/ai_irq.lisp)
    xspe_eval_test(gc_exi_dma ${gc_lisp} ${gc_t}/exi_dma.lisp)
    xspe_eval_test(gc_hle_exi_si_di_bounds ${gc_lisp} ${gc_t}/gc_hle_exi_si_di_bounds.lisp)
    xspe_eval_test(gc_disc ${gc_lisp} ${gc_t}/disc.lisp)
    # the controller's solve onto the abstract HID state, its transform proved (hidpad.lisp)
    xspe_eval_test(gc_hidpad ${gc_lisp} ${XSPE_HID_PROVE} ${gc_t}/hidpad.lisp)
    xspe_eval_test(gc_low ${gc_lisp} ${gc_t}/low.lisp ${gc_t}/run.lisp)
    xspe_lower_test(gc_low ${gc_lisp} ${gc_t}/low.lisp)
    xspe_eval_test(gc_rvz ${gc_lisp} ${gc_t}/rvz_made.lisp ${gc_t}/rvz.lisp ${gc_t}/run.lisp)
    xspe_lower_test(gc_rvz ${gc_lisp} ${gc_t}/rvz_made.lisp ${gc_t}/rvz.lisp)
    # a save state with a disc in: the first run is this test's own, the others are discstate.cmake's
    xspe_lower_run(lower_gc_discstate gc_discstate NO_ECL ${gc_lisp} ${gc_t}/rvz_made.lisp ${gc_t}/discstate.lisp
        ARGS save ${CMAKE_CURRENT_BINARY_DIR}/lower/gc_discstate.img 2 0 --load-state ${CMAKE_CURRENT_BINARY_DIR}/lower/gc_discstate.state)
    set_tests_properties(lower_gc_discstate PROPERTIES FIXTURES_SETUP gc_discstate)
    add_test(NAME gc_discstate COMMAND ${CMAKE_COMMAND} -DEXE=${CMAKE_CURRENT_BINARY_DIR}/lower/gc_discstate${CMAKE_EXECUTABLE_SUFFIX}
        -DOUT=${CMAKE_CURRENT_BINARY_DIR}/gc_discstate -P ${gc_t}/discstate.cmake)
    set_tests_properties(gc_discstate PROPERTIES FIXTURES_REQUIRED gc_discstate)
endif()
# - gc_rec: rec.s as a DOL (mkdol.cmake: llvm-mc and llvm-objcopy), code the recompiler runs a block at a time
#   (the file's header lists what it checks): a function in MEM1 changed by a store between its runs, a loop of
#   native instructions, the time base read across blocks, a load in the middle of a block.
# - gc_rec_same (a build whose Gekko is recompiled): that DOL run interpreted and recompiled, its picture's hash every
#   frame (tests/sys/gba/same.cmake): the same lines.
# - gc_code (the same builds): the lines of code a store or a GX copy reaches, and a copy's span (code.lisp).
if(XSPE_MACHINE STREQUAL "gc" AND XSPE_MACHINE_REC_PAIRS AND NOT XSPE_MACHINE_INTERP)
    xspe_eval_test(gc_code ${gc_lisp} ${gc_t}/code.lisp)
endif()
if(XSPE_MACHINE STREQUAL "gc" AND TARGET ${XSPE_PREFIX})
    find_program(XSPE_LLVM_MC llvm-mc)
    find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
    if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
        message(STATUS "gc_rec, gc_rec_same: not registered, they need llvm-mc and llvm-objcopy")
    else()
        set(gc_out ${CMAKE_CURRENT_BINARY_DIR}/gc)
        add_test(NAME gc_dol COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY}
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${gc_out} -P ${CMAKE_CURRENT_LIST_DIR}/mkdol.cmake)
        set_tests_properties(gc_dol PROPERTIES FIXTURES_SETUP gc_dol)
        # a save state with a display copy that GX keeps on the GPU alone (tests/run/gpustate.cmake)
        if(XSPE_GPU_HAS_VK)
            add_test(NAME gc_gpu_state COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DASM=${CMAKE_CURRENT_LIST_DIR}/gpustate.s
                -DTRIPLE=powerpc-unknown-unknown "-DDREW=copies kept on the GPU [1-9]" -DOUT=${gc_out}/gpustate
                -P ${PROJECT_SOURCE_DIR}/tests/run/gpustate.cmake)
            set_tests_properties(gc_gpu_state PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 600)
        endif()
        add_test(NAME gc_rec COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 5
            --peek 0x00200000 ${gc_out}/rec.dol)
        set_tests_properties(gc_rec PROPERTIES FIXTURES_REQUIRED gc_dol
            PASS_REGULAR_EXPRESSION "peek 00200000 00000001\npeek 00200004 00000002\npeek 00200008 0000012C\npeek 0020000C [0-9A-F]+\npeek 00200010 01020305\npeek 00200014 600D600D\npeek 00200018 00000000\npeek 0020001C 00000000\npeek 00200020 01020304\npeek 00200024 11AA00AA\npeek 00200028 0000BC7A\npeek 0020002C CAFEBABE\npeek 00200030 000003FC\npeek 00200034 00000708\npeek 00200038 [0-9A-F]+\npeek 0020003C 00000012")
        if(XSPE_MACHINE_REC_PAIRS AND NOT XSPE_MACHINE_INTERP)
            add_test(NAME gc_rec_same COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DROMS=${gc_out}/rec.dol -DFRAMES=5 "-DARGS=--frame-hash;1"
                -P ${PROJECT_SOURCE_DIR}/tests/sys/gba/same.cmake)
            set_tests_properties(gc_rec_same PROPERTIES FIXTURES_REQUIRED gc_dol)
        endif()
    endif()
endif()
