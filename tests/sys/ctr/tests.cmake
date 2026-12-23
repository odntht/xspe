# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo 3DS (src/sys/ctr), in a build of it (XSPE_MACHINE=ctr).
# The IPC declarations as an outside tool collects them (tools/ipclist --ctr-sizes) against ctil's table of
# them: the kit's files up to the services' dispatch (src/sys/ctr/kernel/last.lisp), then ipclist.lisp
if(XSPE_MACHINE STREQUAL "ctr")
    list(FIND XSPE_LISP ${PROJECT_SOURCE_DIR}/src/sys/ctr/kernel/last.lisp ctr_last)
    if(ctr_last GREATER 0)
        list(SUBLIST XSPE_LISP 0 ${ctr_last} ctr_ipc_in)
        find_program(XSPE_PYTHON3 python3)
        add_test(NAME ctr_ipclist
            COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/ctr_ipclist.rsp -DPYTHON=${XSPE_PYTHON3} -DMODE=--ctr-sizes
                -DIPCLIST=${PROJECT_SOURCE_DIR}/tools/ipclist/ipclist.py -DDIR=${PROJECT_SOURCE_DIR}/src/sys/ctr
                "-DINPUT=${ctr_ipc_in};${CMAKE_CURRENT_LIST_DIR}/ipclist.lisp" -DOUT=${CMAKE_CURRENT_BINARY_DIR}
                -P ${PROJECT_SOURCE_DIR}/tests/os/horizon/ipclist.cmake)
        set_tests_properties(ctr_ipclist PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
        # the pad's solve onto the abstract HID state, its transform proved (hidpad.lisp)
        xspe_eval_test(ctr_hidpad ${ctr_ipc_in} ${XSPE_HID_PROVE} ${CMAKE_CURRENT_LIST_DIR}/hidpad.lisp)
    endif()
endif()
# The LCDs' glue (src/sys/ctr/gpulcd.lisp, with lcdfix.lisp standing in for the presenter's picture, so no
# machine build is needed): frame buffers given by their virtual addresses, as GSP's SetBufferSwap takes them,
# shown at a vblank in the picture's layout.
set(ctr_t ${CMAKE_CURRENT_LIST_DIR})
set(ctr_src ${PROJECT_SOURCE_DIR}/src/sys/ctr)
xspe_eval_test(ctr_lcd_fb ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A32} ${XSPE_PICA} ${ctr_t}/lcdfix.lisp
    ${ctr_src}/package.lisp ${ctr_src}/params.lisp ${ctr_src}/mem.lisp ${ctr_src}/gpu.lisp ${ctr_src}/gpulcd.lisp
    ${ctr_t}/lcdfb.lisp)
# The Y2R engine (src/sys/ctr/y2r.lisp) on pictures of our own: the input formats, the layouts, the rotations,
# an output with gaps, a stream it refuses.
xspe_eval_test(ctr_y2r ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A32} ${XSPE_PICA}
    ${ctr_src}/package.lisp ${ctr_src}/params.lisp ${ctr_src}/mem.lisp ${ctr_src}/y2r.lisp ${ctr_t}/y2rconv.lisp)
# FCRAM at its linear address and at each mapping (src/sys/ctr/mem.lisp on core's HOST-FMEM-ALIAS): the loader's
# and the heap's pages, ControlMemory MAP and UNMAP with their refusals and their table of 16, a memory block at a
# second address, the aliases made again after a state load, FREE. The reference evaluated, and the unix
# resolute's memory with no file behind it.
set(ctr_alias ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A32} ${ctr_src}/package.lisp ${ctr_src}/params.lisp ${ctr_src}/mem.lisp
    ${ctr_t}/ctralias.lisp)
xspe_eval_test(ctr_alias ${ctr_alias} ${ctr_t}/aliasr.lisp)
xspe_lower_run(lower_ctr_alias ctr_alias ${ctr_alias})
# 3DS LLE tests (src/sys/ctr/lle): hardware units, dual ARM11/ARM9 + CEVA DSP FIRM lowering, and kit boot
if(XSPE_MACHINE STREQUAL "ctr" AND XSPE_MODE STREQUAL "lle")
    set(ctr_lle_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A32} ${XSPE_PICA} ${XSPE_CEVA}
        ${PROJECT_SOURCE_DIR}/src/dev/dev/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/dev/dev.lisp
        ${PROJECT_SOURCE_DIR}/src/dev/irq/gic/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/irq/gic/gic.lisp
        ${PROJECT_SOURCE_DIR}/src/dev/bus/i2c/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/bus/i2c/i2c.lisp ${PROJECT_SOURCE_DIR}/src/dev/bus/i2c/parts.lisp
        ${PROJECT_SOURCE_DIR}/src/dev/storage/blk/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/storage/blk/blk.lisp
        ${PROJECT_SOURCE_DIR}/src/dev/storage/sdcard/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/storage/sdcard/sdcard.lisp
        ${PROJECT_SOURCE_DIR}/src/dev/storage/sdhci/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/storage/sdhci/sdhci.lisp
        ${PROJECT_SOURCE_DIR}/src/dev/timer/rtc/package.lisp ${PROJECT_SOURCE_DIR}/src/dev/timer/rtc/rtc.lisp
        ${ctr_t}/lcdfix.lisp
        ${ctr_src}/package.lisp ${ctr_src}/params.lisp ${ctr_src}/mem.lisp
        ${ctr_src}/cpu.lisp ${ctr_src}/gpu.lisp ${ctr_src}/gpulcd.lisp ${ctr_src}/y2r.lisp
        ${ctr_src}/lle/package.lisp ${ctr_src}/lle/state.lisp ${ctr_src}/lle/cfg.lisp
        ${ctr_src}/lle/irq.lisp ${ctr_src}/lle/pxi.lisp ${ctr_src}/lle/crypto.lisp
        ${ctr_src}/lle/dsp.lisp ${ctr_src}/lle/tmio.lisp ${ctr_src}/lle/io.lisp ${ctr_src}/lle/bus.lisp
        ${ctr_src}/lle/openrom.lisp ${ctr_src}/lle/boot.lisp ${ctr_src}/lle/loop.lisp)
    xspe_eval_test(ctr_lle_dev ${ctr_lle_lisp} ${ctr_t}/lle/dev.lisp)
    xspe_eval_test(ctr_lle_spi_otp ${ctr_lle_lisp} ${ctr_t}/lle/spi_otp.lisp)
    xspe_eval_test(ctr_lle_nspi_codec ${ctr_lle_lisp} ${ctr_t}/lle/nspi_codec.lisp)
    xspe_eval_test(ctr_lle_gpio_card ${ctr_lle_lisp} ${ctr_t}/lle/gpio_card.lisp)
    xspe_eval_test(ctr_lle_mcu_i2c ${ctr_lle_lisp} ${ctr_t}/lle/mcu_i2c.lisp)
    xspe_eval_test(ctr_lle_mpcore_wdt ${ctr_lle_lisp} ${ctr_t}/lle/mpcore_wdt.lisp)
    xspe_eval_test(ctr_lle_cdma_y2r ${ctr_lle_lisp} ${ctr_t}/lle/cdma_y2r.lisp)
    xspe_eval_test(ctr_lle_n3ds_l2c ${ctr_lle_lisp} ${ctr_t}/lle/n3ds_l2c.lisp)
    xspe_eval_test(ctr_lle_n3ds_mem_cfg ${ctr_lle_lisp} ${ctr_t}/lle/n3ds_mem_cfg.lisp)
    xspe_eval_test(ctr_lle_crypto ${ctr_lle_lisp} ${ctr_t}/lle/crypto_hw.lisp)
    xspe_eval_test(ctr_lle_aes_ccm ${ctr_lle_lisp} ${ctr_t}/lle/aes_ccm.lisp)
    xspe_eval_test(ctr_lle_tmio_boot ${ctr_lle_lisp} ${ctr_t}/lle/tmio_boot.lisp)
    xspe_eval_test(ctr_lle_tmio_sd ${ctr_lle_lisp} ${ctr_t}/lle/tmio_sd.lisp)
    xspe_eval_test(ctr_lle_tmio_stream ${ctr_lle_lisp} ${ctr_t}/lle/tmio_stream.lisp)
    xspe_eval_test(ctr_lle_ndma ${ctr_lle_lisp} ${ctr_t}/lle/ndma_hw.lisp)
    xspe_eval_test(ctr_lle_smp_xdma ${ctr_lle_lisp} ${ctr_t}/lle/smp_xdma.lisp)
    xspe_eval_test(ctr_lle_mmu_tcm_exc ${ctr_lle_lisp} ${ctr_t}/lle/mmu_tcm_exc.lisp)
    xspe_eval_test(ctr_lle_pxi_irq_pdc ${ctr_lle_lisp} ${ctr_t}/lle/pxi_irq_pdc.lisp)
    xspe_eval_test(ctr_lle_pdn_lcd_pdc ${ctr_lle_lisp} ${ctr_t}/lle/pdn_lcd_pdc.lisp)
    xspe_eval_test(ctr_lle_dsp_csnd_y2r_mic ${ctr_lle_lisp} ${ctr_t}/lle/dsp_csnd_y2r_mic.lisp)
    xspe_eval_test(ctr_lle_gpu_card_dma ${ctr_lle_lisp} ${ctr_t}/lle/gpu_card_dma.lisp)
    xspe_eval_test(ctr_lle_coldboot_sync ${ctr_lle_lisp} ${ctr_t}/lle/coldboot_sync.lisp)
    xspe_eval_test(ctr_lle_firm_handoff ${ctr_lle_lisp} ${ctr_t}/lle/firm_handoff.lisp)
    xspe_eval_test(ctr_lle_hid_csnd_init ${ctr_lle_lisp} ${ctr_t}/lle/hid_csnd_init.lisp)
    xspe_eval_test(ctr_lle_gsp_pica_init ${ctr_lle_lisp} ${ctr_t}/lle/gsp_pica_init.lisp)
    xspe_eval_test(ctr_lle_mpcore_l2c_init ${ctr_lle_lisp} ${ctr_t}/lle/mpcore_l2c_init.lisp)
    xspe_eval_test(ctr_lle_pxi_roundtrip ${ctr_lle_lisp} ${ctr_t}/lle/pxi_roundtrip.lisp)
    xspe_eval_test(ctr_lle_crypto_aes_sha ${ctr_lle_lisp} ${ctr_t}/lle/crypto_aes_sha.lisp)
    xspe_eval_test(ctr_lle_ndma_irq ${ctr_lle_lisp} ${ctr_t}/lle/ndma_irq.lisp)
    xspe_eval_test(ctr_lle_rsa_otp_init ${ctr_lle_lisp} ${ctr_t}/lle/rsa_otp_init.lisp)
    xspe_eval_test(ctr_lle_sdmmc_dma ${ctr_lle_lisp} ${ctr_t}/lle/sdmmc_dma.lisp)
    xspe_eval_test(ctr_lle_dsp_teakra_boot ${ctr_lle_lisp} ${ctr_t}/lle/dsp_teakra_boot.lisp)
    xspe_eval_test(ctr_lle_csnd_sound ${ctr_lle_lisp} ${ctr_t}/lle/csnd_sound.lisp)
    xspe_eval_test(ctr_lle_hid_i2c_mcu ${ctr_lle_lisp} ${ctr_t}/lle/hid_i2c_mcu.lisp)
    xspe_eval_test(ctr_lle_boot9_firm_chain ${ctr_lle_lisp} ${ctr_t}/lle/boot9_firm_chain.lisp)
    xspe_eval_test(ctr_lle_pica200_cmdlist ${ctr_lle_lisp} ${ctr_t}/lle/pica200_cmdlist.lisp)
    xspe_eval_test(ctr_lle_firm_check ${ctr_lle_lisp} ${ctr_t}/lle/firmchk.lisp)
    xspe_eval_test(ctr_lle_low ${ctr_lle_lisp} ${ctr_t}/lle/low.lisp ${ctr_t}/lle/run.lisp)
    xspe_lower_test(ctr_lle_low ${ctr_lle_lisp} ${ctr_t}/lle/low.lisp)
    if(TARGET ${XSPE_PREFIX} AND XSPE_KIT_RUNS)
        find_package(Python3 COMPONENTS Interpreter QUIET)
        if(Python3_Interpreter_FOUND)
            set(ctr_lle_out ${CMAKE_CURRENT_BINARY_DIR}/ctr_lle)
            add_test(NAME ctr_lle_mkfirm
                COMMAND ${Python3_EXECUTABLE} ${ctr_t}/lle/mkfirm.py ${ctr_lle_out}/test.firm)
            set_tests_properties(ctr_lle_mkfirm PROPERTIES FIXTURES_SETUP ctr_lle_mkfirm)
            add_test(NAME ctr_lle_kit
                COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 1
                    --peek 0x1FF80100 ${ctr_lle_out}/test.firm)
            set_tests_properties(ctr_lle_kit PROPERTIES FIXTURES_REQUIRED ctr_lle_mkfirm
                PASS_REGULAR_EXPRESSION "peek 1FF80100 39534433.*peek 1FF80104 33454C4C")
            # How a FIRM starts with no boot ROM (openrom.lisp): what both CPUs are handed, the vectors, the functions, core 1's
            # wait, and the stop at a function that the stand-in has not (start9.s, start11.s)
            find_program(XSPE_LLVM_MC llvm-mc)
            find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
            if(XSPE_LLVM_MC AND XSPE_LLVM_OBJCOPY)
                add_test(NAME ctr_lle_mkstart
                    COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DPY=${Python3_EXECUTABLE}
                        -DSRC=${ctr_t}/lle -DOUT=${ctr_lle_out} -DPROG=start -P ${ctr_t}/lle/mkpair.cmake)
                set_tests_properties(ctr_lle_mkstart PROPERTIES FIXTURES_SETUP ctr_lle_mkstart)
                add_test(NAME ctr_lle_start COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}> -DFIRM=${ctr_lle_out}/start.firm
                    -DWANT=${ctr_t}/lle/start.want -P ${ctr_t}/lle/peek.cmake)
                set_tests_properties(ctr_lle_start PROPERTIES FIXTURES_REQUIRED ctr_lle_mkstart)
            else()
                message(STATUS "ctr_lle_start: not registered, it needs llvm-mc and llvm-objcopy")
            endif()
        endif()
    endif()
endif()
# The kernel's SVCs from A32 code (src/sys/ctr/kernel/svc.lisp), in an HLE build of the machine:
if(NOT XSPE_MACHINE STREQUAL "ctr" OR NOT XSPE_MODE STREQUAL "hle" OR NOT TARGET ${XSPE_PREFIX})
    return()
endif()
find_program(XSPE_LLVM_MC llvm-mc)
find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
    message(STATUS "ctr_svc_info: not registered, it needs llvm-mc and llvm-objcopy")
    return()
endif()
set(ctr_out ${CMAKE_CURRENT_BINARY_DIR}/ctr)
add_test(NAME ctr_programs
    COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DSRC=${ctr_t} -DOUT=${ctr_out}
        "-DPROGS=svcinfo;socket;timeref;amtest;frdtest;unknown;mictest;irtest;camtest;applets;crotest;udstest;aptprep;aptclose;hidtest;sharedfont" -P ${ctr_t}/mk3dsx.cmake)
set_tests_properties(ctr_programs PROPERTIES FIXTURES_SETUP ctr_prog)
add_test(NAME ctr_svc_info COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 30
    ${ctr_out}/svcinfo.3dsx)
# Each line: what was asked, then R0 (the result), R1 and R2 as the call left them, or their start where nothing
# after it is the answer. 00000010 is the application's process id; D8E007F7 a handle of another kind (or none),
# D8E007ED a type the call has not. The TLS line is the TLS register (TPIDRURO) less what GetThreadInfo 10000 gave.
set(ctr_svcinfo
    "GetProcessId process 00000000 00000010 "
    "GetProcessId thread D8E007F7 00000000 "
    "GetProcessIdOfThread thread 00000000 00000010 "
    "CreateEvent 00000000 "
    "GetProcessIdOfThread event D8E007F7 00000000 "
    "GetThreadInfo thread 0 D8E007ED 00000000 00000000"
    "GetThreadInfo thread 10000 00000000 [0-9A-F]+ 00000000"
    "TLS register less the TLS given 00000000 "
    "GetThreadInfo event 10000 D8E007F7 00000000 00000000"
    "GetHandleInfo process 0 00000000 00000000 00000000"
    "GetHandleInfo process 3 D8E007ED 00000000 00000000"
    "GetHandleInfo process 32107 00000000 00000000 00000000"
    "GetHandleInfo event 1 00000000 00000000 00000000"
    "GetHandleInfo event 0 00000000 00000000 00000000"
    "GetHandleInfo 0 0 D8E007F7 00000000 00000000"
    "FlushProcessDataCache process 00000000 "
    "StoreProcessDataCache process 00000000 "
    "InvalidateProcessDataCache process 00000000 "
    "FlushProcessDataCache thread D8E007F7 "
    "StoreProcessDataCache event D8E007F7 "
    "InvalidateInstructionCacheRange 00000000 "
    "InvalidateEntireInstructionCache 00000000 "
    "GetSystemInfo 10000 80 00000000 04000000 00000000"
    "GetSystemInfo 10000 201 00000000 00000000 00000000"
    "GetSystemInfo 10001 0 D8E007ED 00000000 00000000"
    "GetSystemInfo 0 0 less 0 1 00000000 00000000 00000000"
    "GetProcessInfo process 10005 00000000 00100000 00000000"
    "GetProcessInfo process 10002 00000000 00001000 00000000"
    "GetProcessInfo process 10004 00000000 00001000 00000000"
    "GetProcessInfo process 22 F8C007F4 00000000 00000000"
    "GetProcessInfo process 9 D8E007ED 00000000 00000000"
    "GetProcessInfo thread 0 D8E007F7 00000000 00000000"
    "GetResourceLimit thread D8E007F7 00000000 "
    "GetResourceLimit process 00000000 00000000 "
    "GetResourceLimitLimitValues 2 00000000 00000020 00000000"
    "GetResourceLimitLimitValues 10 D8E007ED 00000000 00000000"
    "GetResourceLimitLimitValues event D8E007F7 00000000 00000000"
    "Break 3 00000000 00000000 00000000"
    "OutputDebugString length -1 00000000 FFFFFFFF "
    "OutputDebugString unmapped E0E01BF5 00000004 "
    "code written at run time 00000001 00000000 00000000"
    "written again, InvalidateInstructionCacheRange 00000002 00000000 00000000"
    "written again, InvalidateEntireInstructionCache 00000003 00000000 00000000"
    "CloseHandle event 00000000 ")
string(JOIN "[^\n]*\nctr: debug: svcinfo: " ctr_svcinfo_re ${ctr_svcinfo})
# in a build with the recompiler (the default; not with -DXSPE_MACHINE_INTERP=ON) the program runs in recompiled
# blocks, some of their instructions native; ctr_svc_info_interp: the same program with --interp runs no block and
# says the same
set(ctr_svcinfo_rec "")
if(NOT XSPE_MACHINE_INTERP)
    set(ctr_svcinfo_rec ".*run: instructions in blocks [1-9][0-9]*, native [1-9]")
endif()
set_tests_properties(ctr_svc_info PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: debug: svcinfo: ${ctr_svcinfo_re}[^\n]*\nctr: the program exited\n.*unknown SVCs 0\n${ctr_svcinfo_rec}")
if(NOT XSPE_MACHINE_INTERP)
    add_test(NAME ctr_svc_info_interp COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --interp
        --frames 30 ${ctr_out}/svcinfo.3dsx)
    set_tests_properties(ctr_svc_info_interp PROPERTIES FIXTURES_REQUIRED ctr_prog
        PASS_REGULAR_EXPRESSION "^run: machine ctr, mode [a-z]+; cpu interpreted [(]--interp[)];.*ctr: debug: svcinfo: ${ctr_svcinfo_re}[^\n]*\nctr: the program exited\n.*unknown SVCs 0\n.*run: instructions in blocks 0, native 0\n")
endif()
# soc:U from its IPC (src/sys/ctr/service/soc.lisp, on src/lib/loopnet.lisp): socket.s gets it from srv:, sends a
# datagram each way and a stream's bytes on 127.0.0.1, waits in a receive until a second thread sends and in a poll
# to its timeout, and is refused a connect and a descriptor it does not hold. A line's words are the SVC's result,
# the reply's result and the call's answer (a descriptor, a count, or the console's negative error), or the words
# its name says: a sockaddr is its length 8, the family 2, the port and the address as the network orders them.
add_test(NAME ctr_socket COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 60
    ${ctr_out}/socket.3dsx)
set(ctr_socket
    "soc:U from srv:, a session 00000001 "
    "Socket before InitializeSockets 00000000 D8E07006 "
    "InitializeSockets 00000000 00000000 "
    "Socket datagrams A 00000000 00000000 00000001"
    "Socket datagrams B 00000000 00000000 00000002"
    "Bind A to 127.0.0.1:0 00000000 00000000 00000000"
    "GetSockName A, its sockaddr 00C00208 0100007F "
    "SendTo from B to A, 5 bytes 00000000 00000000 00000005"
    "RecvFrom on A 00000000 00000000 00000005"
    "the bytes, the sender's sockaddr 626F7270 01C00208 0100007F"
    "SendTo from A back to B 00000000 00000000 00000005"
    "RecvFrom on B 00000000 00000000 00000005"
    "the bytes back 626F7270 "
    "Socket stream S 00000000 00000000 00000003"
    "Socket stream C 00000000 00000000 00000004"
    "Bind S 00000000 00000000 00000000"
    "Listen S 00000000 00000000 00000000"
    "Connect C to S 00000000 00000000 00000000"
    "Accept on S 00000000 00000000 00000005"
    "Send from C, 5 bytes 00000000 00000000 00000005"
    "Recv on E 00000000 00000000 00000005"
    "CreateThread 00000000 "
    "Recv on E, waiting for the second thread 00000000 00000000 00000004"
    "the bytes it sent 6574616C "
    "Poll E for 5 ms 00000000 00000000 00000000"
    "5 ms passed, the revents 00000001 00000000 "
    "Close S 00000000 00000000 00000000"
    "Socket stream D 00000000 00000000 00000003"
    "Connect D to S, closed 00000000 00000000 FFFFFFF2"
    "Close 30, not held 00000000 D8E07007 "
    "ShutdownSockets 00000000 00000000 ")
string(JOIN "[^\n]*\nctr: debug: socket: " ctr_socket_re ${ctr_socket})
set_tests_properties(ctr_socket PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: srv: soc:U\nctr: debug: socket: ${ctr_socket_re}[^\n]*\nctr: the program exited\n.*soc calls 29, waits 2,")
# The same program on the host's network (--net host, the network state's host backend, src/lib/nethost.lisp), in a
# build with it: each socket a host socket on 127.0.0.1, so no byte leaves the machine. Not deterministic: the
# ports are the host's, so a sockaddr's port is any; the run's last lines count the host's calls. And with no
# --net (net_quiet), the run calls none: it does not say them
if(XSPE_NET_HOST_ON)
    add_test(NAME net_host_lo COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --net host --frames 60
        ${ctr_out}/socket.3dsx)
    string(REPLACE "its sockaddr 00C00208" "its sockaddr [0-9A-F][0-9A-F][0-9A-F][0-9A-F]0208" ctr_socket_host_re "${ctr_socket_re}")
    string(REPLACE "sockaddr 626F7270 01C00208" "sockaddr 626F7270 [0-9A-F][0-9A-F][0-9A-F][0-9A-F]0208" ctr_socket_host_re
        "${ctr_socket_host_re}")
    set_tests_properties(net_host_lo PROPERTIES FIXTURES_REQUIRED ctr_prog TIMEOUT 60
        PASS_REGULAR_EXPRESSION "run: network host[^\n]*\n.*ctr: srv: soc:U\nctr: debug: socket: ${ctr_socket_host_re}[^\n]*\nctr: the program exited\n.*soc calls 29,.*\nrun: host network calls [1-9][0-9]*\n")
    add_test(NAME net_quiet COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --frames 60 ${ctr_out}/socket.3dsx)
    set_tests_properties(net_quiet PROPERTIES FIXTURES_REQUIRED ctr_prog
        PASS_REGULAR_EXPRESSION "run: network loop[^\n]*\n.*ctr: the program exited\n.*soc calls 29,"
        FAIL_REGULAR_EXPRESSION "host network calls")
endif()
# The shared page's time reference (src/sys/ctr/loader/boot.lisp, kernel/last.lisp): timeref.s reads the entry the
# counter selects, as libctru's osGetTimeRef does: its tick rate 268111856 Hz as an integer (0FFB0FF0h), which
# osGetTime divides by, no drift, and after a sleep of 20 ms the counter moved on to a later entry.
add_test(NAME ctr_timeref COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 60
    ${ctr_out}/timeref.3dsx)
set_tests_properties(ctr_timeref PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "timeref: the tick rate, low and high 0FFB0FF0 00000000 [^\n]*\nctr: debug: timeref: the drift, low and high 00000000 00000000 [^\n]*\nctr: debug: timeref: after 20 ms: the counter moved, the tick later, 16 ms or more 00000001 00000001 00000001\nctr: the program exited")
# am:app on a console with no add-on content (src/sys/ctr/service/am.lisp): amtest.s asks each of its commands about
# an add-on content's title and an application's. A line's words: the SVC's result, the reply's result (E0E0801F
# InvalidTID, E0E0803C InvalidTIDInList, D8A083FA NotFound) and word 2, or the words its name says.
add_test(NAME ctr_am COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 60
    ${ctr_out}/amtest.3dsx)
set(ctr_am
    "am:app from srv:, a session 00000001 "
    "GetDLCContentInfoCount DLC 00000000 00000000 00000001"
    "GetDLCContentInfoCount application 00000000 E0E0801F 00000000"
    "ListDLCContentInfos DLC 00000000 00000000 00000000"
    "ListDLCContentInfos application 00000000 E0E0803C 00000000"
    "GetDLCTitleInfos a DLC title, the titles' buffer given back 00000000 D8A083FA 0000008A"
    "GetDLCTitleInfos an application 00000000 E0E0803C "
    "GetDLCTitleInfos no title 00000000 00000000 "
    "ListDataTitleTicketInfos data 00000000 00000000 00000000"
    "ListDataTitleTicketInfos application, the header 00000000 E0E0803C 10070040")
string(JOIN "[^\n]*\nctr: debug: am: " ctr_am_re ${ctr_am})
set_tests_properties(ctr_am PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: srv: am:app\nctr: debug: am: ${ctr_am_re}[^\n]*\nctr: the program exited")
# frd:u, the friends module of a console that is offline (src/sys/ctr/service/frd.lisp): frdtest.s logs in and asks
# for a game's server login, each event signalled at once with the module logged out, and asks for the account's
# answers. A line's words: the SVC's result, the reply's result and word 2, or the words its name says.
add_test(NAME ctr_frd COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 60
    ${ctr_out}/frdtest.3dsx)
set(ctr_frd
    "Login 00000000 00000000 "
    "the login's event, a wait of 0 00000000 "
    "HasLoggedIn 00000000 00000000 00000000"
    "IsOnline 00000000 00000000 00000000"
    "GetMyFriendKey, word 3 00000000 00000000 00000000"
    "GetMyPreference, word 3 00000001 00000000 00000001"
    "GetMyProfile, word 3 00000001 00000000 01010101"
    "GetMyPresence, its buffer at r9 \\+ 100h 00000100 00000000 004B0002"
    "GetMyScreenName, word 3 00650070 00000000 00730078"
    "GetMyPlayingGame, word 3 0004000E 00000000 00030700"
    "GetMyComment, word 3 00210079 00000000 00650048"
    "GetFriendKeyList, its buffer's descriptor 00000002 00000000 00000000"
    "RequestGameAuthentication 00000000 00000000 "
    "its event, a wait of 0 00000000 "
    "GetGameAuthenticationData, its buffer at r9 \\+ 100h 00000100 00000000 004E0002"
    "SetClientSdkVersion 00000000 00000000 ")
string(JOIN "[^\n]*\nctr: debug: frd: " ctr_frd_re ${ctr_frd})
set_tests_properties(ctr_frd PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: srv: frd:u\nctr: debug: frd: frd:u from srv:, a session 00000001 [^\n]*\nctr: frd: the console is offline[^\n]*\nctr: debug: frd: ${ctr_frd_re}[^\n]*\nctr: the program exited")
# a command the kit does not describe, of am:app and of a stand-in session (src/sys/ctr/ipc/ipc.lisp, IPC-ZEROS):
# unknown.s's requests carry words of their own; each reply is success with zeros after it, not the request's words
add_test(NAME ctr_unknown COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 60
    ${ctr_out}/unknown.3dsx)
set_tests_properties(ctr_unknown PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "is not described: answered success, its other words 0 \\(once\\)\nctr: debug: unknown: am:app 1002, not described 00000000 00000000 00000000\n.*is not described: answered success, its other words 0 \\(once\\)\nctr: debug: unknown: a stand-in's command 1 00000000 00000000 00000000\nctr: the program exited")
# mic:u sampling silence (src/sys/ctr/service/mic.lisp): mictest.s lends a block and samples a part of 100h bytes in
# PCM8 at 8182 Hz, not looping: the buffer full event after 31.3 ms (18 units of 15 samples), the part silence (80h)
# and the word before it untouched, the block's last word the offset 100h; the settings kept; a rate of 4 refused.
add_test(NAME ctr_mic COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/mictest.3dsx)
set(ctr_mic
    "mic:u from srv:, a session 00000001 "
    "CreateMemoryBlock 00000000 "
    "MapSharedMem 00000000 00000000 "
    "GetBufferFullEvent 00000000 00000000 "
    "StartSampling 00000000 00000000 "
    "IsSampling 00000000 00000000 00000001"
    "the buffer full event, a wait of 1 s 00000000 "
    "the part took 31.3 ms or more, less than 37.3 ms 00000000 00000001 00000001"
    "the part's first and last words, the word before 80808080 80808080 00000000"
    "the offset word, the word after the part 00000100 00000000 "
    "StopSampling 00000000 00000000 "
    "IsSampling after 00000000 00000000 00000000"
    "GetGain after SetGain 2B 00000000 00000000 0000002B")
string(JOIN "[^\n]*\nctr: debug: mic: " ctr_mic_re ${ctr_mic})
set_tests_properties(ctr_mic PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: srv: mic:u\nctr: debug: mic: ${ctr_mic_re}[^\n]*\nctr: mic:u: the rate 4 is none of the console's \\(0 to 3\\): refused \\(E0E0AC01\\)\nctr: debug: mic: StartSampling rate 4 00000000 E0E0AC01 [^\n]*\nctr: the program exited")
# ir:USER with no infrared accessory in range (src/sys/ctr/service/ir.lisp): irtest.s lends a block, whose header
# InitializeIrNopShared writes (byte 14 1) and RequireConnection and Disconnect change (bytes 8, 9 and 12); the
# connection status event never comes; nothing connected, no packet; a block others may only read is refused.
add_test(NAME ctr_ir COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/irtest.3dsx)
set(ctr_ir
    "ir:USER from srv:, a session 00000001 "
    "InitializeIrNopShared 00000000 00000000 "
    "the header's words 2 and 3, the queue's first 00000000 00010000 00000000"
    "RequireConnection, the header's word 2 00000201 00000000 "
    "the connection status event, a wait of 1 ms 09401BFE "
    "SendIrNop 00000000 C8A10C0D "
    "ReleaseReceivedData 1 00000000 C8810FEF "
    "ReleaseReceivedData 0 00000000 00000000 "
    "Disconnect, the header's word 2 00000200 00000000 "
    "FinalizeIrNop 00000000 00000000 ")
string(JOIN "[^\n]*\nctr: debug: ir: " ctr_ir_re ${ctr_ir})
set_tests_properties(ctr_ir PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: srv: ir:USER\nctr: debug: ir: ${ctr_ir_re}[^\n]*\nctr: ir:USER: InitializeIrNopShared's block lets others no write \\(permission 1\\): refused \\(D900182E\\)\nctr: debug: ir: InitializeIrNopShared, others read only 00000000 D900182E [^\n]*\nctr: the program exited")
# cam:u pointed at nothing (src/sys/ctr/service/cam.lisp): camtest.s receives 200h bytes of the outer right camera's
# frame at 30 fps: black (80008000h a word) a frame (33 ms) after StartCapture, the word after it untouched; the vsync
# kept; GetMaxLines and GetMaxBytes of 640 x 480 (4, A00h) and of 0 x 0 (E0E053FD OutOfRange); the trimming centred
# (72, 56, 88); the outer right and the inner camera at once refused (E0E053ED InvalidEnumValue).
add_test(NAME ctr_cam COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/camtest.3dsx)
set(ctr_cam
    "cam:u from srv:, a session 00000001 "
    "DriverInitialize 00000000 00000000 "
    "SetFrameRate 30 fps 00000000 00000000 "
    "Activate the outer right camera 00000000 00000000 "
    "GetVsyncInterruptEvent 00000000 00000000 "
    "SetReceiving 00000000 00000000 "
    "IsFinishedReceiving before StartCapture 00000000 00000000 00000000"
    "StartCapture 00000000 00000000 "
    "IsBusy 00000000 00000000 00000001"
    "the completion event, a wait of 1 s, 33 ms or more 00000000 00000001 "
    "the frame's first and last words, the word after 80008000 80008000 FFFFFFFF"
    "IsFinishedReceiving 00000000 00000000 00000001"
    "the vsync event, a wait of 0 00000000 "
    "GetLatestVsyncTiming 2: the descriptor, the newest nonzero, the other's low word 00040002 00000001 00000000"
    "GetMaxLines 640 480 00000000 00000000 00000004"
    "GetMaxBytes 640 480 00000000 00000000 00000A00"
    "GetMaxLines 0 0 00000000 E0E053FD "
    "GetTrimmingParams after the centre: x0, y0, x1 00000048 00000038 00000058"
    "Activate both the outer right and the inner 00000000 E0E053ED "
    "StopCapture 00000000 00000000 "
    "Activate none 00000000 00000000 "
    "DriverFinalize 00000000 00000000 ")
string(JOIN "[^\n]*\nctr: debug: cam: " ctr_cam_re ${ctr_cam})
set_tests_properties(ctr_cam PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: srv: cam:u\nctr: debug: cam: ${ctr_cam_re}[^\n]*\nctr: the program exited")
# the library applets the kit plays, through APT (src/sys/ctr/service/apt.lisp, applets.lisp): applets.s starts the
# software keyboard four times (the user name "xspe" with OK, button 2; the game's own "ab"; a fixed length of 8 the
# name breaks: Cancel, button 1; a max_length of 2 the name is cut to) and the Mii selector (the kit's Mii, its CRC-16 B9C6, which a Python reading of
# ScarletNX's Mii gives too), each answer the exit parameter (signal 10); an applet the kit does not play refused.
add_test(NAME ctr_applets COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/applets.3dsx)
set(ctr_applets
    "Initialize 00000204 00000000 04000000"
    "ReceiveParameter, the startup: sender, signal, size 00000000 00000001 00000000"
    "keyboard: StartLibraryApplet 00000000 00000000 "
    "keyboard: the exit parameter: sender, signal, size 00000401 0000000A 00000400"
    "keyboard: the button, the length, the text's first word 00000002 00000004 00730078"
    "keyboard, the game's text: the button, the length, the text's first word 00000002 00000002 00620061"
    "keyboard, a rule broken: the button, the length 00000001 00000000 "
    "keyboard, a length of 2: the button, the length, the text's first word 00000002 00000002 00730078"
    "Mii selector: PrepareToStartLibraryApplet 00000000 00000000 "
    "Mii selector: StartLibraryApplet 00000000 00000000 "
    "Mii selector: the exit parameter: sender, signal, size 00000402 0000000A 00000084"
    "Mii selector: cancelled, the Guest index, the Mii's first word 00000000 FFFFFFFF 30000003"
    "Mii selector: the CRC, the nickname's and the author's first words 0000B9C6 00610042 00730078"
    "GetAppletInfo of the closed keyboard 00000000 C880CFFA "
    "PrepareToStartLibraryApplet 408 00000000 C880CFFA "
    "ReceiveParameter, nothing waiting 00000000 C8A0CFEF ")
string(JOIN "[^\n]*\n(ctr: [^d][^\n]*\n)*ctr: debug: applets: " ctr_applets_re ${ctr_applets})
set_tests_properties(ctr_applets PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: debug: applets: ${ctr_applets_re}[^\n]*\nctr: the program exited")
# the same program with --swkbd-text: each keyboard answers that text (UTF-8, its first units 68h and E9h), the game's own
# text too; the fixed length of 8 it breaks is cancelled; the max_length of 2 cuts it, said with both lengths
# "hello" with its e as U+00E9, C3h A9h in UTF-8 (string(ASCII) writes the bytes as given)
string(ASCII 104 195 169 108 108 111 ctr_swkbd_text)
add_test(NAME ctr_applets_text COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    --swkbd-text ${ctr_swkbd_text} ${ctr_out}/applets.3dsx)
set(ctr_applets_text
    "ctr: swkbd: the keyboard answers the --swkbd-text text \\(5 characters\\), as no box asks the player"
    "ctr: debug: applets: keyboard: the button, the length, the text's first word 00000002 00000005 00E90068"
    "ctr: debug: applets: keyboard, the game's text: the button, the length, the text's first word 00000002 00000005 00E90068"
    "ctr: debug: applets: keyboard, a rule broken: the button, the length 00000001 00000000 "
    "ctr: swkbd: the --swkbd-text text is cut from 5 characters to the game's 2"
    "ctr: debug: applets: keyboard, a length of 2: the button, the length, the text's first word 00000002 00000002 00E90068")
string(JOIN ".*" ctr_applets_text_re ${ctr_applets_text})
set_tests_properties(ctr_applets_text PROPERTIES FIXTURES_REQUIRED ctr_prog PASS_REGULAR_EXPRESSION "${ctr_applets_text_re}")
# the same program's keyboard of max_length 2 says the cut, both lengths, and what the game asked of it
add_test(NAME ctr_applets_cut COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/applets.3dsx)
set_tests_properties(ctr_applets_cut PROPERTIES FIXTURES_REQUIRED ctr_prog PASS_REGULAR_EXPRESSION
    "ctr: swkbd: the game opens the software keyboard: type 0, buttons 1, input rule 0, filters 0, up to 2 characters, language 0 \\(0: the system's\\)\nctr: swkbd: the console's user name is cut from 4 characters to the game's 2\n")
# ldr:ro and the CRO format (src/sys/ctr/service/ldr.lisp, cro.lisp): crotest.s lays out a static module exporting
# "entry" (00100044h) and a CRO importing it into .data, with an internal relocation to its own code plus 8
# (00900140h); a load before Initialize refused (D9612FF8), the load and its chain, the unload back to file offsets,
# a load fixed at level 3 (FIXD, its imports dropped), a broken CRO refused (D8601803 InvalidImage), Shutdown. The
# CRO's code is called after each load, the second with other code at the same address: a recompiled build must
# not run a block of the first (ldr.lisp's CPU-CODE-CHANGED).
add_test(NAME ctr_cro COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 60
    ${ctr_out}/crotest.3dsx)
set(ctr_cro
    "ControlMemory, the heap 00000000 08000000 "
    "ldr:ro from srv:, a session 00000001 "
    "LoadCRO_New before Initialize 00000000 D9612FF8 "
    "Initialize 00000000 00000000 "
    "LoadCRO_New: the result, the size kept 00000000 00000000 00001000"
    "the CRO's .data: the import, the internal word, its magic 00100044 00900140 304F5243"
    "the CRS's next, the CRO's previous 00900000 00900000 "
    "the CRO's code, called 00000001 "
    "UnloadCRO 00000000 00000000 "
    "the CRO's segment table and code offset fields after the unload 0000014C 00000138 "
    "LoadCRO_New at fix level 3: the result, the size kept 00000000 00000000 00001000"
    "its magic, its named exports' and named imports' counts 44584946 00000000 00000000"
    "the code of the CRO loaded again at its address, called 00000002 "
    "UnloadCRO of the fixed one 00000000 00000000 "
    "LoadCRO_New of a broken CRO 00000000 D8601803 "
    "Shutdown 00000000 00000000 ")
string(JOIN "[^\n]*\n(ctr: [^d][^\n]*\n)*ctr: debug: cro: " ctr_cro_re ${ctr_cro})
set_tests_properties(ctr_cro PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "ctr: debug: cro: ${ctr_cro_re}[^\n]*\nctr: the program exited")
# nwm::UDS with no other console near (src/sys/ctr/service/uds.lisp): udstest.s scans (300 ms, no network), hosts a
# network of its own alone, binds, pulls nothing, sends to everyone and to a node that is not there, keeps the
# application data, connects to a host that never answers (Timeout after 5 s), and every refusal on the way; then a
# second thread's connection that a Shutdown cuts is refused when it comes again, and its next one waits 5 s; the
# run's lines whole, one after another (40 groups would pass the CMake regex's limit).
add_test(NAME ctr_uds COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 1500
    ${ctr_out}/udstest.3dsx)
set(ctr_uds
    "ctr: debug: uds: nwm::UDS from srv:, a session 00000001 00000000 00000000"
    "ctr: nwm::UDS: command 000B before Initialize: refused \\(C94113F8\\) \\(once\\)"
    "ctr: debug: uds: GetConnectionStatus before Initialize C94113F8 00000000 00000000"
    "ctr: nwm::UDS: Initialize's block \\(handle 00000203\\) is no block of 00002000 bytes: refused \\(D9001830\\)"
    "ctr: debug: uds: Initialize, a block of 1000h said to be 2000h D9001830 00000000 00000000"
    "ctr: debug: uds: Initialize: the result, the copy descriptor, an event 00000000 00000000 00000001"
    "ctr: debug: uds: GetConnectionStatus: the status, word 13 00000000 00000003 00000000"
    "ctr: nwm::UDS: no other console is near: a scan finds no network \\(once\\)"
    "ctr: debug: uds: RecvBeaconBroadcastData: the result, the total size, the entries 00000000 0000000C 00000000"
    "ctr: debug: uds: the scan took 300 ms or more 00000001 00000000 00000000"
    "ctr: nwm::UDS: BeginHostingNetwork: max nodes 1 \\(2 to 16\\), application data 0 bytes \\(200 at most\\): refused \\(E10113EA\\)"
    "ctr: debug: uds: BeginHostingNetwork of one node E10113EA 00000000 00000000"
    "ctr: nwm::UDS: hosting a network: no other console is near, so nobody joins \\(once\\)"
    "ctr: debug: uds: BeginHostingNetwork of four 00000000 00000000 00000000"
    "ctr: debug: uds: the connection status event, a wait of 0 00000000 00000000 00000000"
    "ctr: debug: uds: GetConnectionStatus: the status, the node and the nodes changed 00000000 00000006 00010001"
    "ctr: debug: uds: GetConnectionStatus again: the node and the nodes changed, word 13 00000000 00000001 00010401"
    "ctr: debug: uds: GetNodeInformation 1: the seed 00000000 55667788 11223344"
    "ctr: debug: uds: GetNodeInformation 2 C90113FA 00000000 00000000"
    "ctr: debug: uds: GetChannel 00000000 0000000B 00000000"
    "ctr: debug: uds: Bind 1 on channel 1: the result, the copy descriptor, an event 00000000 00000000 00000001"
    "ctr: nwm::UDS: Bind of id 00000002 on the data channel 1: an id or channel 0, or a channel already bound: refused \\(E10113EA\\)"
    "ctr: debug: uds: Bind 2 on channel 1 too E10113EA 00000000 00000000"
    "ctr: nwm::UDS: Bind's receive size 00000100 is under 5F4h: refused \\(E10113E9\\)"
    "ctr: debug: uds: Bind 3 with 100h bytes E10113E9 00000000 00000000"
    "ctr: debug: uds: PullPacket: the result, the size, the buffer's descriptor 00000000 00000000 00100002"
    "ctr: debug: uds: PullPacket of a bind not made C8A113EA 00000000 00000000"
    "ctr: debug: uds: SendTo everyone 00000000 00000000 00000000"
    "ctr: debug: uds: SendTo node 2 C90113FA 00000000 00000000"
    "ctr: debug: uds: SendTo of 5C7h bytes E10113E9 00000000 00000000"
    "ctr: debug: uds: SetApplicationData 00000000 00000000 00000000"
    "ctr: debug: uds: GetApplicationData: the result, the size, the data 00000000 00000004 44434241"
    "ctr: debug: uds: GetApplicationData with room for 2 00000000 00000000 00000000"
    "ctr: debug: uds: DisconnectNetwork of the host C8A111EA 00000000 00000000"
    "ctr: debug: uds: Unbind 1: the result, the id 00000000 00000001 00000000"
    "ctr: debug: uds: the bind's event, a wait of 0 00000000 00000000 00000000"
    "ctr: debug: uds: Unbind 0 E10113EA 00000000 00000000"
    "ctr: debug: uds: DestroyNetwork 00000000 00000000 00000000"
    "ctr: debug: uds: DestroyNetwork again C8A111EA 00000000 00000000"
    "ctr: debug: uds: GetConnectionStatus: the status, word 13 00000000 00000003 00000000"
    "ctr: nwm::UDS: ConnectToNetwork: no host is near to answer: it times out after 5 s \\(C92113FE\\) \\(once\\)"
    "ctr: debug: uds: ConnectToNetwork: the result, 5 s or more C92113FE 00000001 00000000"
    "ctr: debug: uds: GetConnectionStatus: the status 00000000 00000003 00000000"
    "ctr: debug: uds: EjectClient 2, not hosting E0A113EA 00000000 00000000"
    "ctr: debug: uds: EjectClient 1 E10113EA 00000000 00000000"
    "ctr: debug: uds: DecryptBeaconData C8A113FA 00000000 00000000"
    "ctr: debug: uds: command 23h, the scan channels 00000000 00000421 00000000"
    "ctr: debug: uds: Shutdown 00000000 00000000 00000000"
    "ctr: nwm::UDS: command 001A before Initialize: refused \\(C94113F8\\) \\(once\\)"
    "ctr: debug: uds: GetChannel after Shutdown C94113F8 00000000 00000000"
    "ctr: debug: uds: Initialize again 00000000 00000000 00000000"
    "ctr: debug: uds: Shutdown during the second thread's connection 00000000 00000000 00000000"
    "ctr: nwm::UDS: command 001E before Initialize: refused \\(C94113F8\\) \\(once\\)"
    "ctr: debug: uds: Initialize after its connection came again 00000000 00000000 00000000"
    "ctr: debug: uds: the second thread: its connection cut, its next one, 5 s or more C94113F8 C92113FE 00000001"
    "ctr: debug: uds: Shutdown 00000000 00000000 00000000")
string(JOIN "\n" ctr_uds_re ${ctr_uds})
set_tests_properties(ctr_uds PROPERTIES FIXTURES_REQUIRED ctr_prog
    PASS_REGULAR_EXPRESSION "${ctr_uds_re}\nctr: the program exited")
# APT's PrepareToCloseApplication and CloseApplication (src/sys/ctr/service/apt.lisp): aptprep.s is refused
# before Initialize (C8A0CC04), with the startup's Wakeup waiting (C8A0CC02) and not back to the system
# (C8A0CC04), and runs on past a CloseApplication nothing prepared; aptclose.s prepares, closes and sleeps for
# ever, and the run ends at the next vblank. Each run's lines whole, one after another.
add_test(NAME ctr_apt_prepare COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/aptprep.3dsx)
set(ctr_apt_prepare
    "ctr: debug: aptprep: APT:U from srv:, a session 00000001 00000000 00000000"
    "ctr: APT: PrepareToCloseApplication before Initialize: no application is active, refused \\(C8A0CC04\\)"
    "ctr: debug: aptprep: PrepareToCloseApplication before Initialize C8A0CC04 00000000 00000000"
    "ctr: APT: application 300 initialized"
    "ctr: debug: aptprep: Initialize 00000000 00000000 00000000"
    "ctr: debug: aptprep: PrepareToCloseApplication with the Wakeup waiting C8A0CC02 00000000 00000000"
    "ctr: debug: aptprep: ReceiveParameter: the result, the sender, the signal 00000000 00000000 00000001"
    "ctr: APT: PrepareToCloseApplication not back to the system \\(0\\): no Home Menu or system applet runs to go to, refused \\(C8A0CC04\\)"
    "ctr: debug: aptprep: PrepareToCloseApplication not back to the system C8A0CC04 00000000 00000000"
    "ctr: debug: aptprep: CloseApplication not prepared 00000000 00000000 00000000"
    "ctr: debug: aptprep: 100 ms later, running 00000001 00000000 00000000"
    "ctr: debug: aptprep: PrepareToCloseApplication back to the system 00000000 00000000 00000000"
    "ctr: the program exited")
string(JOIN "\n" ctr_apt_prepare_re ${ctr_apt_prepare})
set_tests_properties(ctr_apt_prepare PROPERTIES FIXTURES_REQUIRED ctr_prog PASS_REGULAR_EXPRESSION "${ctr_apt_prepare_re}")
add_test(NAME ctr_apt_close COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 120
    ${ctr_out}/aptclose.3dsx)
set(ctr_apt_close
    "ctr: debug: aptclose: APT:U from srv:, a session 00000001 00000000 00000000"
    "ctr: APT: application 300 initialized"
    "ctr: debug: aptclose: Initialize and the Wakeup: the result, the sender, the signal 00000000 00000000 00000001"
    "ctr: debug: aptclose: PrepareToCloseApplication back to the system 00000000 00000000 00000000"
    "ctr: debug: aptclose: CloseApplication 00000000 00000000 00000000"
    "ctr: APT: the application closed itself \\(CloseApplication\\) and no Home Menu takes it back: the run ends, as the console ends its process")
string(JOIN "\n" ctr_apt_close_re ${ctr_apt_close})
set_tests_properties(ctr_apt_close PROPERTIES FIXTURES_REQUIRED ctr_prog PASS_REGULAR_EXPRESSION "${ctr_apt_close_re}")
# The loader (src/sys/ctr/loader: crypt.lisp, ncch.lisp, cia.lisp, tar.lisp, z3ds.lisp, dlc.lisp) on mkctr.c's images
# (mkload.cmake; made-up keys, ctrload.s as their code): each image's code says which NCCH it came from, then what
# fs:USER reads of SelfNCCH's RomFS (0) and the update's (5) at 0 and at 1003h, what am:app says of the game's DLC,
# and what the NCCH archive reads of the game's RomFS and of the DLC's contents 1, 2 (left out of its CIA) and 0, and
# of the Mii data archive (src/lib/mii/cfl.lisp: its RomFS's header, CFL_Res.dat's first word).
# The same lines from the plain NCCH, the encrypted one (crypto method 01, version 2's counters), the CIA (its CBC
# layer, method 00, version 1's counters), the bundle of that CIA, the cartridge image (method 0A) with its update
# in partition 7 (0B) and the same as a z3ds (zstd frames of 16 KiB, checksums), the CIA with --update and the
# encrypted NCCH with --dlc; the keys from --keys, from a plain
# key dump's names, and from ~/.3ds; then each refusal by its line: no keys, wrong keys, no generator, seed crypto,
# an update and a DLC of another title. mkctr's layers are held to the openssl command's AES by no test here: see
# the PR (check-fix.py); mkctr's ciphers are tools/emummc's, which tools_emummc holds to known answers.
set(ctr_load ${CMAKE_CURRENT_BINARY_DIR}/ctrload)
add_test(NAME ctr_load_images
    COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY} -DCC=${CMAKE_C_COMPILER} -DSRC=${ctr_t}
        -DEMUMMC=${PROJECT_SOURCE_DIR}/tools/emummc -DOUT=${ctr_load} -P ${ctr_t}/mkload.cmake)
set_tests_properties(ctr_load_images PROPERTIES FIXTURES_SETUP ctr_load)
set(ctr_kit $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 30)
# the lines of a run: its code's (WHO: game or update), SelfNCCH's two RomFSs (UPD5: whose RomFS type 5 is), am:app's
# (DLC: the count and the list's three words, then each content's open and reads, as ctr_load_dlc_lines makes them)
function(ctr_load_lines out who upd5 count listed entry dlc)
    set(l
        "ctr: debug: ctrload: code from ${who}"
        "ctr: srv: fs:USER"
        "ctr: debug: ctrload: OpenFileDirectly SelfNCCH, the type 00000000 00000000 00000000"
        "ctr: debug: ctrload: game RomFS at 0"
        "ctr: debug: ctrload: game RomFS at 1003"
        "ctr: debug: ctrload: OpenFileDirectly SelfNCCH, the type 00000000 00000000 00000005"
        "ctr: debug: ctrload: ${upd5} RomFS at 0"
        "ctr: debug: ctrload: ${upd5} RomFS at 1003"
        "ctr: srv: am:app"
        "ctr: debug: ctrload: GetDLCContentInfoCount 00000000 00000000 ${count}"
        "ctr: debug: ctrload: ListDLCContentInfos 00000000 00000000 ${listed}"
        "ctr: debug: ctrload: the second entry, its state, the third's state ${entry}"
        "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 00000000 00000000"
        "ctr: debug: ctrload: game RomFS at 0"
        "ctr: debug: ctrload: game RomFS at 1003"
        ${dlc}
        "ctr: fs: the Mii data archive \\(0004009B00010202\\) is the kit's own Mii parts, made in code \\(677200 bytes\\)"
        "ctr: debug: ctrload: OpenFileDirectly NCCH, the Mii data archive 00000000 00000000 00000000"
        "ctr: debug: ctrload: the Mii data archive's RomFS: its header, its data 00000028 00000090 00000000"
        "ctr: debug: ctrload: CFL_Res.dat's sections and version 05090014 00000000 00000000"
        "ctr: the program exited")
    string(JOIN "\n" re ${l})
    set(${out} "${re}" PARENT_SCOPE)
endfunction()
set(ctr_load_nodlc
    "ctr: fs: the game reads the title 0004008C0F800100, which is not installed: not found \\(once\\)"
    "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 C8804478 00000001"
    "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 C8804478 00000002"
    "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 C8804478 00000000")
set(ctr_load_dlc
    "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 00000000 00000001"
    "ctr: debug: ctrload: dlc 1 RomFS at 0"
    "ctr: debug: ctrload: dlc 1 RomFS at 1003"
    "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 C8804478 00000002"
    "ctr: debug: ctrload: OpenFileDirectly NCCH, the content 00000000 00000000 00000000"
    "ctr: debug: ctrload: dlc 0 RomFS at 0"
    "ctr: debug: ctrload: dlc 0 RomFS at 1003")
ctr_load_lines(ctr_load_game game game 00000001 00000000 "00000000 00000000 00000000" "${ctr_load_nodlc}")
ctr_load_lines(ctr_load_upd update update 00000001 00000000 "00000000 00000000 00000000" "${ctr_load_nodlc}")
ctr_load_lines(ctr_load_withdlc game game 00000003 00000003 "00010001 00000003 00000002" "${ctr_load_dlc}")
# NAME, the lines' regex, then the kit's arguments
function(ctr_load_test name re)
    add_test(NAME ${name} COMMAND ${ctr_kit} ${ARGN})
    set_tests_properties(${name} PROPERTIES FIXTURES_REQUIRED ctr_load PASS_REGULAR_EXPRESSION "${re}"
        ENVIRONMENT "HOME=${ctr_load}/nohome")
endfunction()
ctr_load_test(ctr_load_plain "${ctr_load_game}" ${ctr_load}/plain.cxi)
ctr_load_test(ctr_load_cxi "ctr: title ctrload game\n.*${ctr_load_game}" --keys ${ctr_load}/aes_keys.txt
    ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_cia "${ctr_load_game}" --keys ${ctr_load}/aes_keys.txt ${ctr_load}/game.cia)
ctr_load_test(ctr_load_bundle "ctr: the bundle's game is game.cia, [0-9]+ bytes at 600\n.*${ctr_load_game}"
    --keys ${ctr_load}/aes_keys.txt ${ctr_load}/game.bcia)
ctr_load_test(ctr_load_cci "ctr: NCSD, the game's update in partition 7 at .*ctr: title ctrload update\n.*${ctr_load_upd}"
    --keys ${ctr_load}/aes_keys.txt ${ctr_load}/game.cci)
ctr_load_test(ctr_load_z3ds "ctr: z3ds, 100352 bytes of game in 7 frames of 16384 bytes at most\n.*ctr: NCSD, the game's update in partition 7 at .*${ctr_load_upd}"
    --keys ${ctr_load}/aes_keys.txt ${ctr_load}/game.z3ds)
ctr_load_test(ctr_load_update "ctr: the update 0004000E0F800100 laid over the game\n.*${ctr_load_upd}"
    --keys ${ctr_load}/aes_keys.txt --update ${ctr_load}/update.cia ${ctr_load}/game.cia)
ctr_load_test(ctr_load_dlc "ctr: the DLC 0004008C0F800100, 3 contents\n.*${ctr_load_withdlc}"
    --keys ${ctr_load}/aes_keys.txt --dlc ${ctr_load}/dlc.cia ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_keydump "${ctr_load_game}" --keys ${ctr_load}/dump.txt ${ctr_load}/game.cxi)
# a name given again with another value (aes_keys.txt's dev block): its first line is taken, and that is said once
# for each name the load asks, with both lines and never a value (no 16 digits of one, in either case); the same
# values again (same.txt, in lowercase) say nothing
set(ctr_load_twice)
foreach(k "generatorConstant 3 12" "slot0x2CKeyX 4 13" "slot0x25KeyX 5 14")
    separate_arguments(k)
    list(GET k 0 name)
    list(GET k 1 first)
    list(GET k 2 again)
    list(APPEND ctr_load_twice
        "keys: ${ctr_load}/aes_keys.txt: ${name} is on line ${first}, and again on line ${again} with another value: line ${first}'s is taken")
endforeach()
string(JOIN "\n" ctr_load_twice_re ${ctr_load_twice})
# each value's first and last 16 digits (mkctr's generator, slot 2C's, slot 25's, the dev block's), both cases
set(ctr_load_key_digits 2122232425262728 292A2B2C2D2E2F30 3132333435363738 393A3B3C3D3E3F40 4142434445464748
    494A4B4C4D4E4F50 A1A2A3A4A5A6A7A8 A9AAABACADAEAFB0)
foreach(d IN LISTS ctr_load_key_digits)
    string(TOLOWER "${d}" dl)
    list(APPEND ctr_load_key_digits ${dl})
endforeach()
list(REMOVE_DUPLICATES ctr_load_key_digits)
string(JOIN "|" ctr_load_key_digits ${ctr_load_key_digits})
ctr_load_test(ctr_load_twicekeys "${ctr_load_twice_re}\n.*${ctr_load_game}" --keys ${ctr_load}/aes_keys.txt
    ${ctr_load}/game.cxi)
set_tests_properties(ctr_load_twicekeys PROPERTIES FAIL_REGULAR_EXPRESSION "${ctr_load_key_digits}")
ctr_load_test(ctr_load_samekeys "${ctr_load_game}" --keys ${ctr_load}/same.txt ${ctr_load}/game.cxi)
set_tests_properties(ctr_load_samekeys PROPERTIES FAIL_REGULAR_EXPRESSION "is on line|${ctr_load_key_digits}")
# the default place: ~/.3ds/aes_keys.txt
add_test(NAME ctr_load_home COMMAND ${ctr_kit} ${ctr_load}/game.cxi)
set_tests_properties(ctr_load_home PROPERTIES FIXTURES_REQUIRED ctr_load PASS_REGULAR_EXPRESSION "${ctr_load_game}"
    ENVIRONMENT "HOME=${ctr_load}/home")
# the refusals
ctr_load_test(ctr_load_nohome "ctr: the image is encrypted, and there are no 3DS keys: ~/.3ds/aes_keys.txt is not there"
    ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_nokeys "ctr: the 3DS keys ${ctr_load}/none.txt \\(--keys\\) cannot be opened"
    --keys ${ctr_load}/none.txt ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_wrongkeys
    "ctr: the game's NCCH's ExHeader does not read as its hash says: are the 3DS keys ${ctr_load}/wrong.txt \\(--keys\\) your console's\\?"
    --keys ${ctr_load}/wrong.txt ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_nogen "ctr: the 3DS keys ${ctr_load}/nogen.txt \\(--keys\\) have no generator"
    --keys ${ctr_load}/nogen.txt ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_emptykeys
    "ctr: the 3DS keys ${ctr_load}/empty.txt \\(--keys\\) are not a keys file: one is from 1 to 1048576 bytes"
    --keys ${ctr_load}/empty.txt ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_seed "ctr: the NCCH uses seed crypto \\(a title's seed, from the system's seeddb\\): not described yet"
    --keys ${ctr_load}/aes_keys.txt ${ctr_load}/seed.cxi)
ctr_load_test(ctr_load_notupdate
    "ctr: ${ctr_load}/game.cia \\(--update\\) is the title 000400000F800100, not this game's update \\(0004000E0F800100\\)"
    --keys ${ctr_load}/aes_keys.txt --update ${ctr_load}/game.cia ${ctr_load}/game.cxi)
ctr_load_test(ctr_load_notdlc
    "ctr: ${ctr_load}/update.cia \\(--dlc\\) is the title 0004000E0F800100, not this game's add-on content \\(0004008C0F800100\\)"
    --keys ${ctr_load}/aes_keys.txt --dlc ${ctr_load}/update.cia ${ctr_load}/game.cxi)
# hid:USER's sensors, touch screen and circle pad (src/sys/ctr/service/hid.lisp): hidtest.s, driven by hid.pad, maps
# the block, reads the gyroscope's calibration (Azahar's 0, 6700, -6700 on each axis), enables the accelerometer and
# the gyroscope and waits for each one's event, reads their last entries at rest (gravity along -y, 512 a g; no turn)
# and their raw entries (-2x, -2z, 2y; x, z, -y), then the touch screen's last entry after the pen let go (its place
# kept, not valid: the script's .5 .75 is 160, 119 of the lower screen through the window's 65535ths) and the circle
# pad pushed right (Azahar's rim, 9Ah).
add_test(NAME ctr_hid COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 90
    --pad-script ${ctr_t}/hid.pad ${ctr_out}/hidtest.3dsx)
set(ctr_hid
    "ctr: debug: hid: hid:USER from srv:, a session 00000001 00000000 00000000"
    "ctr: debug: hid: GetIPCHandles 00000000 00000000 00000000"
    "ctr: debug: hid: MapMemoryBlock 00000000 00000000 00000000"
    "ctr: debug: hid: the gyroscope's calibration, words 0 to 2 1A2C0000 0000E5D4 E5D41A2C"
    "ctr: debug: hid: words 3 and 4 1A2C0000 0000E5D4 00000000"
    "ctr: debug: hid: the accelerometer's event, 100 ms at most 00000000 00000000 00000000"
    "ctr: debug: hid: the accelerometer's last entry 00000000 FFFFFE00 00000000"
    "ctr: debug: hid: its raw entry 00000000 00000000 FFFFFC00"
    "ctr: debug: hid: the gyroscope's event, 100 ms at most 00000000 00000000 00000000"
    "ctr: debug: hid: the gyroscope's last entry 00000000 00000000 00000000"
    "ctr: debug: hid: its raw entry 00000000 00000000 00000000"
    "ctr: debug: hid: the touch screen after a release: x, y, valid 000000A0 00000077 00000000"
    "ctr: debug: hid: the circle pad pushed right: x, y 0000009A 00000000 00000000"
    "ctr: the program exited")
string(JOIN "\n" ctr_hid_re ${ctr_hid})
set_tests_properties(ctr_hid PROPERTIES FIXTURES_REQUIRED ctr_prog PASS_REGULAR_EXPRESSION "${ctr_hid_re}")
# APT:GetSharedFont (src/sys/ctr/service/apt.lisp, font.lisp): resolves ctr/shared_font.romfs beside the binary
# even when ctest runs kit from tests/ instead of the build root (#816)
if(TARGET ctr_shared_font)
    add_test(NAME ctr_shared_font COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic
        --frames 30 ${ctr_out}/sharedfont.3dsx)
    set_tests_properties(ctr_shared_font PROPERTIES FIXTURES_REQUIRED ctr_prog PASS_REGULAR_EXPRESSION
        "ctr: APT: the shared font at [0-9A-F]+, [0-9]+ bytes\n.*ctr: debug: sharedfont: GetSharedFont 00000000 [0-9A-F]+ 00000001")
endif()
