# SPDX-License-Identifier: GPL-3.0-or-later
# The Wii machine (src/sys/wii on src/sys/gc), in a build of it (XSPE_MACHINE=wii: Broadway CPU
# model broadway, MEM2 at 10000000h, Hollywood MMIO and minimal synchronous IOS HLE):
# - wii_dev: MEM2, Broadway high BATs, Hollywood registers and IOS IPC on hand-made cases;
# - wii_low / lower_wii_low: an assembled Broadway DOL boots, checks PVR, executes code from MEM2,
#   issues IOS IPC calls with external IRQ handling, and renders a 4-bar XFB in MEM2;
# - wii_rec / wii_rec_same: an assembled .dol run by the wii binary (interpreted and recompiled).
if(XSPE_MACHINE STREQUAL "wii")
    set(wii_t ${CMAKE_CURRENT_LIST_DIR})
    set(wii_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_PPC_MACHINE} ${XSPE_GX} ${XSPE_GCDSP} ${XSPE_GC} ${XSPE_WII})
    xspe_eval_test(wii_dev ${wii_lisp} ${wii_t}/dev.lisp)
    xspe_eval_test(wii_dsp_aidma ${wii_lisp} ${wii_t}/dsp_aidma.lisp)
    xspe_eval_test(wii_dsp_mb ${wii_lisp} ${wii_t}/../gc/dsp_mb.lisp)
    xspe_eval_test(wii_dsp_cp_stall ${wii_lisp} ${wii_t}/../gc/dsp_cp_stall.lisp)
    xspe_eval_test(wii_dsp_lle ${wii_lisp} ${wii_t}/../gc/dsp_lle.lisp)
    xspe_eval_test(wii_dsp_accel ${wii_lisp} ${wii_t}/../gc/dsp_accel.lisp)
    xspe_eval_test(wii_aram_dma ${wii_lisp} ${wii_t}/../gc/aram_dma.lisp)
    xspe_eval_test(wii_ownmem ${XSPE_CORE} ${PROJECT_SOURCE_DIR}/tests/lib/win1g.lisp ${XSPE_LIB}
        ${XSPE_PPC_MACHINE} ${XSPE_GX} ${XSPE_GCDSP} ${XSPE_GC} ${XSPE_WII} ${wii_t}/../gc/ownmem.lisp)
    xspe_eval_test(wii_si_exi ${wii_lisp} ${wii_t}/si_exi.lisp)
    xspe_eval_test(wii_si_poll ${wii_lisp} ${wii_t}/../gc/si_poll.lisp)
    xspe_eval_test(wii_pi_fifo ${wii_lisp} ${wii_t}/../gc/pi_fifo.lisp)
    xspe_eval_test(wii_bus_mmio ${wii_lisp} ${wii_t}/bus_mmio.lisp)
    xspe_eval_test(wii_vi_pi ${wii_lisp} ${wii_t}/vi_pi.lisp)
    xspe_eval_test(wii_gx_pe_irq ${wii_lisp} ${wii_t}/gx_pe_irq.lisp)
    xspe_eval_test(wii_gx_wg ${wii_lisp} ${wii_t}/../gc/gx_wg.lisp)
    xspe_eval_test(wii_cp_fifo ${wii_lisp} ${wii_t}/../gc/cp_fifo.lisp)
    xspe_eval_test(wii_mi_prot ${wii_lisp} ${wii_t}/../gc/mi_prot.lisp)
    xspe_eval_test(wii_di_irq ${wii_lisp} ${wii_t}/../gc/di_irq.lisp)
    xspe_eval_test(wii_ai_irq ${wii_lisp} ${wii_t}/../gc/ai_irq.lisp)
    xspe_eval_test(wii_exi_dma ${wii_lisp} ${wii_t}/../gc/exi_dma.lisp)
    xspe_eval_test(wii_disc ${wii_lisp} ${wii_t}/disc.lisp)
    # the common key from the user's file, and an encrypted disc without it refused
    xspe_eval_test(wii_keys ${wii_lisp} ${wii_t}/keys.lisp)
    xspe_eval_test(wii_di_ext ${wii_lisp} ${wii_t}/di_ext.lisp)
    xspe_eval_test(wii_dol_start ${wii_lisp} ${wii_t}/dol_start.lisp)
    xspe_eval_test(wii_ios ${wii_lisp} ${wii_t}/ios.lisp)
    xspe_eval_test(wii_es_ext ${wii_lisp} ${wii_t}/es_ext.lisp)
    xspe_eval_test(wii_bt ${wii_lisp} ${wii_t}/bt.lisp)
    xspe_eval_test(wii_bt_handshake ${wii_lisp} ${wii_t}/bt_handshake.lisp)
    xspe_eval_test(wii_bt_ext ${wii_lisp} ${wii_t}/bt_ext.lisp)
    xspe_eval_test(wii_bt_classic ${wii_lisp} ${wii_t}/bt_classic.lisp)
    xspe_eval_test(wii_bt_host ${wii_lisp} ${wii_t}/bt_host.lisp)
    xspe_eval_test(wii_bt_mplus ${wii_lisp} ${wii_t}/bt_mplus.lisp)
    xspe_eval_test(wii_bt_board ${wii_lisp} ${wii_t}/bt_board.lisp)
    xspe_eval_test(wii_bt_guitar ${wii_lisp} ${wii_t}/bt_guitar.lisp)
    xspe_eval_test(wii_net_crypto ${wii_lisp} ${wii_t}/net_crypto.lisp)
    xspe_eval_test(wii_ssl ${wii_lisp} ${wii_t}/ssl.lisp)
    xspe_eval_test(wii_wd ${wii_lisp} ${wii_t}/wd.lisp)
    xspe_eval_test(wii_so ${wii_lisp} ${wii_t}/so.lisp)
    xspe_eval_test(wii_kd_time ${wii_lisp} ${wii_t}/kd_time.lisp)
    xspe_eval_test(wii_wbfs ${wii_lisp} ${wii_t}/wbfs.lisp)
    xspe_eval_test(wii_wbfs_integrity ${wii_lisp} ${wii_t}/wbfs_integrity.lisp)
    xspe_eval_test(wii_sdio ${wii_lisp} ${wii_t}/sdio.lisp)
    xspe_eval_test(wii_kbd ${wii_lisp} ${wii_t}/kbd.lisp)
    xspe_eval_test(wii_stm_usb ${wii_lisp} ${wii_t}/stm_usb.lisp)
    xspe_eval_test(wii_fs_list ${wii_lisp} ${wii_t}/fs_list.lisp)
    xspe_eval_test(wii_hw_fs ${wii_lisp} ${wii_t}/hw_fs.lisp)
    xspe_eval_test(wii_hw_alarm_crypto ${wii_lisp} ${wii_t}/hw_alarm_crypto.lisp)
    xspe_eval_test(wii_hw_crypto_dma ${wii_lisp} ${wii_t}/hw_crypto_dma.lisp)
    xspe_eval_test(wii_hw_gpio ${wii_lisp} ${wii_t}/hw_gpio.lisp)
    xspe_eval_test(wii_hw_ipc_resets ${wii_lisp} ${wii_t}/hw_ipc_resets.lisp)
    xspe_eval_test(wii_hw_nand ${wii_lisp} ${wii_t}/hw_nand.lisp)
    xspe_eval_test(wii_hw_nand_rw ${wii_lisp} ${wii_t}/hw_nand_rw.lisp)
    xspe_eval_test(wii_hw_usb ${wii_lisp} ${wii_t}/hw_usb.lisp)
    xspe_eval_test(wii_hw_sdhc ${wii_lisp} ${wii_t}/hw_sdhc.lisp)
    xspe_eval_test(wii_ios_fixes ${wii_lisp} ${wii_t}/ios_fixes.lisp)
    xspe_eval_test(wii_ios_usbv5 ${wii_lisp} ${wii_t}/ios_usbv5.lisp)
    xspe_eval_test(wii_es_tmd_sync ${wii_lisp} ${wii_t}/es_tmd_sync.lisp)
    xspe_eval_test(wii_es_titles ${wii_lisp} ${wii_t}/titles_made.lisp ${wii_t}/es_titles.lisp)
    xspe_eval_test(wii_titles ${wii_lisp} ${wii_t}/titles_made.lisp ${wii_t}/titles.lisp)
    xspe_eval_test(wii_gx_mem2_fifo ${wii_lisp} ${wii_t}/gx_mem2_fifo.lisp)
    xspe_eval_test(wii_hw_otp_boot ${wii_lisp} ${wii_t}/hw_otp_boot.lisp)
    xspe_eval_test(wii_hw_boot_regs ${wii_lisp} ${wii_t}/hw_boot_regs.lisp)
    xspe_eval_test(wii_hw_mem2_mirror ${wii_lisp} ${wii_t}/hw_mem2_mirror.lisp)
    xspe_eval_test(wii_hw_core_sha ${wii_lisp} ${wii_t}/hw_core_sha.lisp)
    xspe_eval_test(wii_hle_ios_stm_net_bt ${wii_lisp} ${wii_t}/wii_hle_ios_stm_net_bt.lisp)
    xspe_eval_test(wii_hle_es_fs_di_boot ${wii_lisp} ${wii_t}/wii_hle_es_fs_di_boot.lisp)
    xspe_eval_test(wii_hle_net_usb_hid_bt ${wii_lisp} ${wii_t}/wii_hle_net_usb_hid_bt.lisp)
    xspe_eval_test(wii_hle_wbfs_di_crypto ${wii_lisp} ${wii_t}/wii_hle_wbfs_di_crypto.lisp)
    xspe_eval_test(wii_hle_di_dvdlow_ioctls ${wii_lisp} ${wii_t}/wii_hle_di_dvdlow_ioctls.lisp)
    xspe_eval_test(wii_hle_sdio_nand_saves ${wii_lisp} ${wii_t}/wii_hle_sdio_nand_saves.lisp)
    xspe_eval_test(wii_hle_stm_ncd_kd_bounds ${wii_lisp} ${wii_t}/wii_hle_stm_ncd_kd_bounds.lisp)
    xspe_eval_test(wii_hle_es_ticket_tmd_bounds ${wii_lisp} ${wii_t}/wii_hle_es_ticket_tmd_bounds.lisp)
    xspe_eval_test(wii_hle_ssl_usb_bounds ${wii_lisp} ${wii_t}/wii_hle_ssl_usb_bounds.lisp)
    xspe_eval_test(wii_hle_ios_batch6 ${wii_lisp} ${wii_t}/wii_hle_ios_batch6.lisp)
    xspe_eval_test(wii_hle_batch7 ${wii_lisp} ${wii_t}/titles_made.lisp ${wii_t}/wii_hle_batch7.lisp)
    xspe_eval_test(wii_low ${wii_lisp} ${wii_t}/low.lisp ${wii_t}/run.lisp)
    xspe_lower_test(wii_low ${wii_lisp} ${wii_t}/low.lisp)
    if(XSPE_MODE STREQUAL "lle")
        set(wii_lle_lisp ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_PPC_MACHINE} ${XSPE_A32} ${XSPE_GX} ${XSPE_GCDSP} ${XSPE_GC} ${XSPE_WII}
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/package.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/mmu.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/starlet.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/dev/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/dev/dev.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/usb/core/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/usb/core/core.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/usb/core/hidkbd.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/usb/core/usbdev.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/usb/ohci/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/usb/ohci/ohci.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/blk/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/blk/blk.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/sdcard/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/sdcard/sdcard.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/sdcard/sdio.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/sdhci/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/storage/sdhci/sdhci.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/net/wlan/package.lisp
            ${PROJECT_SOURCE_DIR}/src/dev/net/wlan/bcm4318.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/wlan.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/btusb.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/usb.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/run.lisp
            ${PROJECT_SOURCE_DIR}/src/sys/wii/lle/sffs.lisp)
        xspe_eval_test(wii_lle_starlet ${wii_lle_lisp} ${wii_t}/starlet_lle.lisp)
        xspe_eval_test(wii_lle_run ${wii_lle_lisp} ${wii_t}/broadway_start.lisp ${wii_t}/starlet_run.lisp)
        xspe_eval_test(wii_lle_flash_image ${wii_lle_lisp} ${wii_t}/titles_made.lisp ${wii_t}/flash_image.lisp)
        xspe_eval_test(wii_lle_ipc ${wii_lle_lisp} ${wii_t}/starlet_lle_ipc.lisp)
        xspe_eval_test(wii_lle_boot0 ${wii_lle_lisp} ${wii_t}/broadway_start.lisp ${wii_t}/starlet_lle_boot0.lisp)
        xspe_eval_test(wii_lle_mmu_ddr ${wii_lle_lisp} ${wii_t}/starlet_lle_mmu_ddr.lisp)
        xspe_eval_test(wii_lle_timer_gpio ${wii_lle_lisp} ${wii_t}/starlet_lle_timer_gpio.lisp)
        xspe_eval_test(wii_lle_di_sd ${wii_lle_lisp} ${wii_t}/starlet_lle_di_sd.lisp)
        xspe_eval_test(wii_lle_usb_ehci_ohci ${wii_lle_lisp} ${wii_t}/starlet_lle_usb_ehci_ohci.lisp)
        xspe_eval_test(wii_lle_di_exi ${wii_lle_lisp} ${wii_t}/starlet_lle_di_exi.lisp)
        xspe_eval_test(wii_lle_boot2_crypto ${wii_lle_lisp} ${wii_t}/starlet_lle_boot2_crypto.lisp)
        xspe_eval_test(wii_lle_ios_handoff ${wii_lle_lisp} ${wii_t}/broadway_start.lisp ${wii_t}/starlet_lle_ios_handoff.lisp)
        xspe_eval_test(wii_lle_sdhc_dma ${wii_lle_lisp} ${wii_t}/starlet_lle_sdhc_dma.lisp)
        xspe_eval_test(wii_lle_broadway_irqs ${wii_lle_lisp} ${wii_t}/broadway_start.lisp ${wii_t}/starlet_lle_broadway_irqs.lisp)
        xspe_eval_test(wii_lle_di_dvd_dma ${wii_lle_lisp} ${wii_t}/starlet_lle_di_dvd_dma.lisp)
        xspe_eval_test(wii_lle_gpio_otp_seeprom ${wii_lle_lisp} ${wii_t}/starlet_lle_gpio_otp_seeprom.lisp)
        xspe_eval_test(wii_lle_exi_sram_rtc ${wii_lle_lisp} ${wii_t}/starlet_lle_exi_sram_rtc.lisp)
        xspe_eval_test(wii_lle_dsp_ai_irq ${wii_lle_lisp} ${wii_t}/starlet_lle_dsp_ai_irq.lisp)
        xspe_eval_test(wii_lle_si_vi_irqs ${wii_lle_lisp} ${wii_t}/starlet_lle_si_vi_irqs.lisp)
        xspe_eval_test(wii_lle_pi_cp_pe_irqs ${wii_lle_lisp} ${wii_t}/starlet_lle_pi_cp_pe_irqs.lisp)
        xspe_eval_test(wii_lle_boot0_boot2_sysmenu ${wii_lle_lisp} ${wii_t}/broadway_start.lisp ${wii_t}/starlet_lle_boot0_boot2_sysmenu.lisp)
        xspe_eval_test(wii_lle_full_system_loop ${wii_lle_lisp} ${wii_t}/broadway_start.lisp ${wii_t}/starlet_lle_full_system_loop.lisp)
    endif()
endif()
if(XSPE_MACHINE STREQUAL "wii" AND TARGET ${XSPE_PREFIX})
    find_program(XSPE_LLVM_MC llvm-mc)
    find_program(XSPE_LLVM_OBJCOPY llvm-objcopy)
    if(NOT XSPE_LLVM_MC OR NOT XSPE_LLVM_OBJCOPY)
        message(STATUS "wii_rec, wii_rec_same: not registered, they need llvm-mc and llvm-objcopy")
    else()
        set(wii_out ${CMAKE_CURRENT_BINARY_DIR}/wii)
        add_test(NAME wii_dol COMMAND ${CMAKE_COMMAND} -DMC=${XSPE_LLVM_MC} -DOBJCOPY=${XSPE_LLVM_OBJCOPY}
            -DSRC=${CMAKE_CURRENT_LIST_DIR} -DOUT=${wii_out} -P ${CMAKE_CURRENT_LIST_DIR}/mkdol.cmake)
        set_tests_properties(wii_dol PROPERTIES FIXTURES_SETUP wii_dol)
        add_test(NAME wii_rec COMMAND $<TARGET_FILE:${XSPE_PREFIX}> --headless --no-gpu --deterministic --frames 4
            --peek 0x10200000 ${wii_out}/prog.dol)
        set_tests_properties(wii_rec PROPERTIES FIXTURES_REQUIRED wii_dol
            PASS_REGULAR_EXPRESSION "peek 10200000 00087102\npeek 10200004 00000021\npeek 10200008 04000001\npeek 1020000C 00000000\npeek 10200010 0000012C\npeek 10200014 600D600D")
        if(XSPE_MACHINE_REC_PAIRS AND NOT XSPE_MACHINE_INTERP)
            add_test(NAME wii_rec_same COMMAND ${CMAKE_COMMAND} -DKIT=$<TARGET_FILE:${XSPE_PREFIX}>
                -DROMS=${wii_out}/prog.dol -DFRAMES=4 "-DARGS=--frame-hash;1"
                -P ${PROJECT_SOURCE_DIR}/tests/sys/gba/same.cmake)
            set_tests_properties(wii_rec_same PROPERTIES FIXTURES_REQUIRED wii_dol)
        endif()
    endif()
endif()
