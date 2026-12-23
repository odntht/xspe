# SPDX-License-Identifier: GPL-3.0-or-later
# The PS2 machine (src/sys/ps2): the EE kernel HLE (DECI2 too) and the
# INTC's interrupt on small programs, the IOP's HLE servers on hand-made
# calls, PATH3's mask, CPCOND0, the IOP's R3000A on a program, and the
# binary booting a disc (XSPE_TEST_PS2_DISC, not registered when empty).
# Only in a build of it (XSPE_MACHINE=ps2: its CPU's accesses go through its
# memory map, src/isa/mips/bus.lisp, which XSPE_MIPS then holds).
if(XSPE_MACHINE STREQUAL "ps2")
set(ps2_t ${CMAKE_CURRENT_LIST_DIR})
set(ps2_files ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_GS} ${XSPE_VU} ${XSPE_RCNT} ${XSPE_DEV_AUDIO_SPU} ${XSPE_SPU2} ${XSPE_DEV} ${XSPE_OHCI}
    ${XSPE_PS2})
# lowered: the evaluator is too slow for programs of thousands of instructions
xspe_lower_test(ps2_kern ${ps2_files} ${ps2_t}/kern.lisp)
# ExecPS2: the next program in memory starts in thread 1 with its gp and argv, the old program's threads and
# handlers gone
xspe_lower_test(ps2_kexec ${ps2_files} ${ps2_t}/kexec.lisp)
# an i-variant syscall (iSignalSema) from a thread switches no thread; SignalSema does
xspe_lower_test(ps2_kisig ${ps2_files} ${ps2_t}/kisig.lisp)
# the EE's clocks in the middle of a run: a timer and Count read twice move as the instructions between take, the
# performance counters count the cycles of the modes they are set for, and a timer's MODE written again drops no tick
xspe_lower_test(ps2_clocks ${ps2_files} ${ps2_t}/clocks.lisp)
# VU0's micro program started by VCALLMS and VCALLMSR: TPC read after it ends counts pairs
xspe_lower_test(ps2_vu0 ${ps2_files} ${ps2_t}/vu0.lisp)
# VU1's registers through VU0's data memory: by VU0's programs and by the EE's macro mode
xspe_lower_test(ps2_vu0window ${ps2_files} ${ps2_t}/vu0window.lisp)
# the memory card's file system as MCMAN keeps it: the format, ECC, directories, files across clusters, handles,
# removals and FILEIO's errors for them
xspe_lower_test(ps2_mcfs ${ps2_files} ${ps2_t}/mcfs.lisp)
# save states and the cards: a card is as its file is, whatever the state had (tests/run/cardstate.c)
xspe_lower_test(ps2_cardstate ${PROJECT_SOURCE_DIR}/tests/run/cardstate.h ${ps2_files} ${ps2_t}/cardstate.lisp
    ${PROJECT_SOURCE_DIR}/tests/run/cardstate.c)
# a card's file on a full disk, and one that is no card's; the limit on a file's bytes is POSIX's (setrlimit)
if(UNIX)
    xspe_lower_test(ps2_cardfile ${PROJECT_SOURCE_DIR}/tests/run/cardstate.h ${ps2_files} ${ps2_t}/cardfile.lisp
        ${PROJECT_SOURCE_DIR}/tests/run/cardstate.c)
endif()
# SetGsCrt's mode: PAL's vertical blank at 50 Hz, its line of 64 us; NTSC's 59.94 Hz
xspe_lower_test(ps2_video ${ps2_files} ${ps2_t}/video.lisp)
# FILEIO's writes: the TTY's descriptors print, a disc file takes none (#121); rom0:ROMVER's bytes
xspe_eval_test(ps2_fileio ${ps2_files} ${ps2_t}/fileio.lisp)
# the EE's SIO debug console (KPUTCHAR): long lines stay whole and a full buffer keeps the next character (#105)
xspe_eval_test(ps2_kputchar ${ps2_files} ${ps2_t}/kputchar.lisp)
xspe_lower_test(ps2_intc ${ps2_files} ${ps2_t}/intc.lisp)
xspe_lower_test(ps2_deci2 ${ps2_files} ${ps2_t}/deci2.lisp)
# every name of the machine's files defined once: the EE's and the IOP's kernels share the package. A build loads
# show.lisp or showgen.lisp (machine.cmake), so each is checked with the other files and not with each other
add_test(NAME ps2_defs_once COMMAND ${CMAKE_COMMAND} -DDIR=${PROJECT_SOURCE_DIR}/src/sys/ps2
    "-DALTERNATES=show.lisp;showgen.lisp" -P ${ps2_t}/defsonce.cmake)
# the IOP's RPC servers called directly, the GIF and the DMAC through their registers (no EE program)
xspe_eval_test(ps2_iop ${ps2_files} ${ps2_t}/iop.lisp)
# the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
xspe_eval_test(ps2_hidpad ${ps2_files} ${XSPE_HID_PROVE} ${ps2_t}/hidpad.lisp)
xspe_eval_test(ps2_gif ${ps2_files} ${ps2_t}/gif.lisp)
# a host to local transfer the device declines marks its pages newer here (show.lisp's GS-TRANSFER-BEGUN,
# gsdecline.lisp), evaluated with no device: in a build whose binary loads show.lisp (a Vulkan presenter)
if(xspe_ps2_show MATCHES "/show\\.lisp$")
    xspe_eval_test(ps2_gsdecline ${XSPE_CORE} ${XSPE_LIB} ${XSPE_MIPS} ${XSPE_GS} ${XSPE_VU} ${XSPE_SPIRV} ${XSPE_VK}
        ${XSPE_PRESENT} ${XSPE_GS_RASTER} ${XSPE_RCNT} ${XSPE_DEV_AUDIO_SPU} ${XSPE_SPU2} ${XSPE_DEV} ${XSPE_OHCI} ${XSPE_PS2}
        ${PROJECT_SOURCE_DIR}/src/sys/ps2/video.lisp ${xspe_ps2_show} ${ps2_t}/gsdecline.lisp)
endif()
xspe_eval_test(ps2_ipu ${ps2_files} ${ps2_t}/ipu.lisp)
xspe_eval_test(ps2_dmac ${ps2_files} ${ps2_t}/dmac.lisp)
# the IOP's R3000A on its memory map, a program assembled in the test
xspe_eval_test(ps2_iopcpu ${ps2_files} ${ps2_t}/iopcpu.lisp)
# loadcore: IRX files made in the test loaded, relocated, linked and started
xspe_eval_test(ps2_iopmod ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopmod.lisp)
# the kernel's threads, semaphores, event flags, interrupts, memory and printf, run by an IRX made in the test
xspe_eval_test(ps2_iopthr ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopthr.lisp)
# CreateThread with a stack size near 2^32, lowered as the kit runs it
xspe_lower_test(ps2_iopcrt ${ps2_files} ${ps2_t}/iopcrt.lisp)
# thbase's answers as a console's, from ps2autotests' thread programs, run by an IRX made in the test
xspe_eval_test(ps2_iopth2 ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopth2.lisp)
# thvpool's pools over heaplib's heaps, as ps2autotests' vpool programs, run by an IRX made in the test
xspe_eval_test(ps2_iopvpl ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopvpl.lisp)
# the kernel's message boxes, as ps2autotests' cases, run by an IRX made in the test
xspe_eval_test(ps2_iopmbx ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopmbx.lisp)
# the kernel's alarms beside its delays, run by an IRX made in the test
xspe_eval_test(ps2_iopalm ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopalm.lisp)
# the VBLANK line: vblank's own handler on it, and a module's after releasing it, run by an IRX made in the test
xspe_eval_test(ps2_iopvbl ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopvbl.lisp)
# iWakeupThread from a handler on the thread its interrupt came in: a wakeup counted, by an IRX made in the test
xspe_eval_test(ps2_iopwup ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopwup.lisp)
xspe_eval_test(ps2_iopstk ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopstk.lisp)
# sifcmd and sifman: an RPC server run by an IRX, called from the EE's side
xspe_eval_test(ps2_iopsif ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopsif.lisp)
# sifrpc as a client: a module binds and calls a server on the EE (the test answers as the EE), and sysclib's setjmp
xspe_eval_test(ps2_iopcli ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopcli.lisp)
# intrman's DMA channel interrupts, sifcmd's command handlers, sifman's SetDmaIntr and cdvdman's version, by an IRX
xspe_eval_test(ps2_iopdma ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopdma.lisp)
# an IRX given as the program, run by the IOP alone as ps2link's execiop does
xspe_eval_test(ps2_irxrun ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/irxrun.lisp)
# LOADFILE's loads of a disc's modules on the IOP, beside the EE's clock
xspe_eval_test(ps2_ioplf ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/ioplf.lisp)
# the SIO2 and its DMA channels through their registers, sio2man's steps
xspe_eval_test(ps2_sio2 ${ps2_files} ${ps2_t}/sio2.lisp)
# the DualShock 2 on the SIO2's pad ports
xspe_eval_test(ps2_ds2 ${ps2_files} ${ps2_t}/ds2.lisp)
# the memory cards on the SIO2's card ports
xspe_eval_test(ps2_mcard ${ps2_files} ${ps2_t}/mcard.lisp)
# the IOP's root counters through their registers
xspe_eval_test(ps2_iopcnt ${ps2_files} ${ps2_t}/iopcnt.lisp)
# the SPU2 on the bus, its DMA channels 4 and 7, its line 9 and its clock
xspe_eval_test(ps2_spu2 ${ps2_files} ${ps2_t}/spu2.lisp)
# the USB host controller on the bus, its line 22, its channel's enable in DPCR2 and its clock
xspe_eval_test(ps2_usb ${ps2_files} ${ps2_t}/usb.lisp)
xspe_eval_test(ps2_ilink ${ps2_files} ${ps2_t}/ilink.lisp)
# dmacman, vblank, thfpool, modload, secrman, timrman, cdvdman and ioman, called as imports
xspe_eval_test(ps2_iopk2 ${ps2_files} ${ps2_t}/irx.lisp ${ps2_t}/iopk2.lisp)
# PS2 disc loader over DVD CHD v5 (zlib) and CD CHD v5 (cdzl Mode 2 Form 1)
xspe_eval_test(ps2_chd ${ps2_files} ${ps2_t}/chd.lisp)
# a save state with a picture the GS's memory on the device holds alone (tests/run/gpustate.cmake)
if(TARGET ${XSPE_PREFIX} AND XSPE_GPU_HAS_VK)
    find_program(XSPE_LLVM_MC llvm-mc)
    find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
    if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
        message(STATUS "ps2_gpu_state: not registered, it needs llvm-mc and llvm-objcopy")
    else()
        add_test(NAME ps2_gpu_state COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
            -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DASM=${ps2_t}/gpustate.s
            -DTRIPLE=mipsel-unknown-unknown -DMCPU=mips3 "-DDREW=gs on the GPU: [1-9]"
            "-DOTHER=--gs cpu|last picture hash;--gs check|gs check: [1-9][0-9]* pictures, 0 words"
            -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps2_gpustate -P ${PROJECT_SOURCE_DIR}/tests/run/gpustate.cmake)
        set_tests_properties(ps2_gpu_state PROPERTIES SKIP_REGULAR_EXPRESSION "SKIP: " RUN_SERIAL TRUE TIMEOUT 600)
    endif()
endif()

# Vib-Ripple (or another PS2 disc) in the binary, headless and deterministic:
# kitdisc.cmake checks the boot and the pictures' hashes (tests/sys/ps2/disc.txt)
include(${PROJECT_SOURCE_DIR}/tests/input.cmake)
xspe_test_input(XSPE_TEST_PS2_DISC FILEPATH "a PS2 disc image the binary boots in the game runs gamerun_ps2_disc and gamerun_ps2_disc_3d" gamerun_ps2_disc gamerun_ps2_disc_3d)
if(TARGET ${XSPE_PREFIX} AND XSPE_TEST_PS2_DISC_GIVEN)
    add_custom_target(gamerun_ps2_disc
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS2_DISC}"
            -DEXPECTED=${ps2_t}/disc.txt -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps2_disc -P ${ps2_t}/kitdisc.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
    # further, with a pad script: the intro's 3D scene (about 200 s)
    add_custom_target(gamerun_ps2_disc_3d
        COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> "-DDISC=${XSPE_TEST_PS2_DISC}"
            -DEXPECTED=${ps2_t}/disc3d.txt -DOUT=${CMAKE_CURRENT_BINARY_DIR}/ps2_disc_3d -P ${ps2_t}/kitdisc.cmake
        DEPENDS ${XSPE_PREFIX} USES_TERMINAL VERBATIM)
endif()
endif()
