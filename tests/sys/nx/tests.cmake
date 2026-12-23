# SPDX-License-Identifier: GPL-3.0-or-later
# The Switch's T210 as a bus (src/sys/nx/soc), in a build with its devices
# (the lle mode): its CCPLEX blocks reached at their physical
# addresses as fusee's SetupCpu and StartCpu reach them, no CPU.
# The machine's files without its presenter glue (gpudraw.lisp and gpuvk-prog.lisp, which need the
# Maxwell ISA and the presenter, since 0c32d8b6; raster.lisp of a build on the software rasterizer): these tests drive no GPU.
set(nx_t_machine ${XSPE_NX})
list(FILTER nx_t_machine EXCLUDE REGEX "/(raster|swshow)\\.lisp$|/gpu(comp|comp-sm53|vk|vk-sm53|dx12|draw|vk-prog|present|wb)\\.lisp$|/isa/nvsass/")
if(XSPE_SOC)
    xspe_eval_test(nx_soc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/soc.lisp)
    xspe_eval_test(nx_soc_lic ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/soc_lic.lisp)
    xspe_eval_test(nx_tmr_wdt ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/tmr_wdt.lisp)
    xspe_eval_test(nx_bpmp_evp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/bpmp_evp.lisp)
    xspe_eval_test(nx_soc_media ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/soc_media.lisp)
    xspe_eval_test(nx_host1x_cdma ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/host1x_cdma.lisp)
    xspe_eval_test(nx_ccplex_tz ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/ccplex_tz.lisp)
    xspe_eval_test(nx_pmc_scratch ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/pmc_scratch.lisp)
    xspe_eval_test(nx_ahb_gizmo ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/ahb_gizmo.lisp)
    xspe_eval_test(nx_mc_smmu ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/mc_smmu.lisp)
    xspe_eval_test(nx_mc_carveout ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/mc_carveout.lisp)
    xspe_eval_test(nx_mc_tzdram ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/mc_tzdram.lisp)
    xspe_eval_test(nx_dc_syncpt ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/dc_syncpt.lisp)
    xspe_eval_test(nx_se_crypto ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/se_crypto.lisp)
    xspe_eval_test(nx_apbdma ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/apbdma.lisp)
    xspe_eval_test(nx_i2c_gpio ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/i2c_gpio.lisp)
    xspe_eval_test(nx_tsec_sdmmc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/tsec_sdmmc.lisp)
    xspe_eval_test(nx_fuse_kfuse ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/fuse_kfuse.lisp)
    xspe_eval_test(nx_sb_sysreg ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/sb_sysreg.lisp)
    xspe_eval_test(nx_car_pll ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/car_pll.lisp)
    xspe_eval_test(nx_apb_misc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/apb_misc.lisp)
    xspe_eval_test(nx_rtc_alarm ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/rtc_alarm.lisp)
    xspe_eval_test(nx_pwm_serial ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/pwm_serial.lisp)
    xspe_eval_test(nx_ape_mbox ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/ape_mbox.lisp)
    xspe_eval_test(nx_emc_dfll ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/emc_dfll.lisp)
    xspe_eval_test(nx_xusb_sysctr ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/xusb_sysctr.lisp)
    xspe_eval_test(nx_bpmp_cache_flow ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/bpmp_cache_flow.lisp)
    xspe_eval_test(nx_dsi_syncpt ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/dsi_syncpt.lisp)
    xspe_eval_test(nx_gm20b_bar0 ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/gm20b_bar0.lisp)
    xspe_eval_test(nx_se_tz_ctxsav ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/se_tz_ctxsav.lisp)
    xspe_eval_test(nx_pmc_sec_clamp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/pmc_sec_clamp.lisp)
    xspe_eval_test(nx_wdt_expiry ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/wdt_expiry.lisp)
    xspe_eval_test(nx_pmic_mselect ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/pmic_mselect.lisp)
    xspe_eval_test(nx_sor_therm ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/sor_therm.lisp)
    xspe_eval_test(nx_mipi_dcb_sema ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/mipi_dcb_sema.lisp)
    xspe_eval_test(nx_ipatch_usb1_actmon ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/ipatch_usb1_actmon.lisp)
    xspe_eval_test(nx_sysctr1_qspi_adma ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/sysctr1_qspi_adma.lisp)
endif()
# The CCPLEX (src/sys/nx/ccplex): the a57 model's cores on that bus, their
# release and warm reset, the exclusive monitors' events.
if(XSPE_CCPLEX)
    xspe_eval_test(nx_ccplex ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex.lisp)
    xspe_eval_test(nx_gic_irq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/gic_irq.lisp)
    xspe_eval_test(nx_ccplex_timer ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_timer.lisp)
    xspe_eval_test(nx_flow_ccplex ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/flow_ccplex.lisp)
    xspe_eval_test(nx_ccplex_smp_gic ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_smp_gic.lisp)
    xspe_eval_test(nx_ccplex_el1_mmu ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_el1_mmu.lisp)
    xspe_eval_test(nx_ccplex_timer_uart ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_timer_uart.lisp)
    xspe_eval_test(nx_ccplex_el0_svc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_el0_svc.lisp)
    xspe_eval_test(nx_ccplex_gic_spi ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_gic_spi.lisp)
    xspe_eval_test(nx_ccplex_mmu_fault ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_mmu_fault.lisp)
    xspe_eval_test(nx_ccplex_se_crypto ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_se_crypto.lisp)
    xspe_eval_test(nx_ccplex_sdmmc_boot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_sdmmc_boot.lisp)
    xspe_eval_test(nx_ccplex_rtc_i2c_pmc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_rtc_i2c_pmc.lisp)
    xspe_eval_test(nx_ccplex_mc_smmu_emc ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_mc_smmu_emc.lisp)
    xspe_eval_test(nx_ccplex_smp_sgi ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_smp_sgi.lisp)
    xspe_eval_test(nx_ccplex_nvgpu_mmio ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_nvgpu_mmio.lisp)
    xspe_eval_test(nx_ccplex_host1x_dc_vic ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_host1x_dc_vic.lisp)
    xspe_eval_test(nx_ccplex_el1_el0_svc_mmu ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_el1_el0_svc_mmu.lisp)
    xspe_eval_test(nx_ccplex_timer_gic_preempt ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_timer_gic_preempt.lisp)
    xspe_eval_test(nx_ccplex_el0_ipc_sharedmem ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_el0_ipc_sharedmem.lisp)
    xspe_eval_test(nx_ccplex_se_keyslot_sha_rng ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_se_keyslot_sha_rng.lisp)
    xspe_eval_test(nx_ccplex_tsec_pmc_keyload ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_tsec_pmc_keyload.lisp)
    xspe_eval_test(nx_ccplex_car_emc_psci_smp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_car_emc_psci_smp.lisp)
    xspe_eval_test(nx_ccplex_nvgpu_host1x_syncpt_irq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_nvgpu_host1x_syncpt_irq.lisp)
    xspe_eval_test(nx_ccplex_horizon_kthread_futex ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_horizon_kthread_futex.lisp)
    xspe_eval_test(nx_ccplex_horizon_full_boot_chain ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_horizon_full_boot_chain.lisp)
    xspe_eval_test(nx_ccplex_pk11_pk21_secmon_boot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_pk11_pk21_secmon_boot.lisp)
    xspe_eval_test(nx_ccplex_dc_dsi_vsync_irq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_dc_dsi_vsync_irq.lisp)
    xspe_eval_test(nx_ccplex_apbdma_uart_spi_gpio_irq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_apbdma_uart_spi_gpio_irq.lisp)
    xspe_eval_test(nx_ccplex_xusb_dfll_dvfs ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_xusb_dfll_dvfs.lisp)
    xspe_eval_test(nx_ccplex_sdmmc_emmc_dma_gpt_boot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_sdmmc_emmc_dma_gpt_boot.lisp)
    xspe_eval_test(nx_ccplex_smmu_pt_fault_dma ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${CMAKE_CURRENT_LIST_DIR}/ccplex_smmu_pt_fault_dma.lisp)
endif()
# The APE and its ADSP (src/sys/nx/soc/ape.lisp, src/sys/nx/adsp): reset lines,
# shared mailboxes, hardware semaphores, TSC latch, ARAM aperture, Cortex-A9
# execution, WFI reporting and private timer PPIs.
if(XSPE_ADSP)
    xspe_eval_test(nx_adsp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/adsp.lisp)
    xspe_eval_test(nx_adsp_ptmr ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/adsp_ptmr.lisp)
    xspe_eval_test(nx_adsp_wfi_l2c ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/adsp_wfi_l2c.lisp)
    xspe_eval_test(nx_ccplex_ape_adsp_mailbox_irq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/ccplex_ape_adsp_mailbox_irq.lisp)
endif()
# The BPMP (src/sys/nx/bpmp): ARM7TDMI execution from IRAM, FLOW_CTLR COP halt/wake,
# LIC COP IRQ delivery and EVP vector dispatch (UNVERIFIED live boot).
if(XSPE_BPMP)
    xspe_eval_test(nx_bpmp_step ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_step.lisp)
    xspe_eval_test(nx_bpmp_irq_wake ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_irq_wake.lisp)
    xspe_eval_test(nx_irom_boot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/irom_boot.lisp)
    xspe_eval_test(nx_emmc_boot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${CMAKE_CURRENT_LIST_DIR}/emmc_boot.lisp)
    xspe_eval_test(nx_pk11_reboot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/pk11_reboot.lisp)
    xspe_eval_test(nx_se_pmc_handoff ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/se_pmc_handoff.lisp)
    xspe_eval_test(nx_ccplex_handoff ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/ccplex_handoff.lisp)
    xspe_eval_test(nx_ccplex_bpmp_sync ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/ccplex_bpmp_sync.lisp)
    xspe_eval_test(nx_ccplex_pkg1_pkg2_boot ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/ccplex_pkg1_pkg2_boot.lisp)
    xspe_eval_test(nx_ccplex_bpmp_lp0_sleep_wake ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64} ${XSPE_A32} ${XSPE_HORIZON} ${nx_t_machine}
        ${XSPE_DEV} ${XSPE_GIC} ${XSPE_I2C} ${XSPE_SPI} ${XSPE_SERIAL} ${XSPE_BT} ${XSPE_GPIO} ${XSPE_FB} ${XSPE_BLK} ${XSPE_SDCARD} ${XSPE_SDHCI} ${XSPE_TEGRA}
        ${XSPE_SOC} ${XSPE_CCPLEX} ${XSPE_ADSP} ${CMAKE_CURRENT_LIST_DIR}/bpmp_present_stub.lisp
        ${XSPE_BPMP} ${CMAKE_CURRENT_LIST_DIR}/ccplex_bpmp_lp0_sleep_wake.lisp)
endif()
# The NVN hooks' layer in hle (src/sys/nx/nvn, loaded through src/os/horizon/nn):
# per-call-family tests checking the Maxwell methods emitted and their execution
# through src/isa/sm53 and os/horizon/nn's single hook mechanism.
set(XSPE_LISP_SAVED ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/files.cmake)
set(nx_nvn_hz ${XSPE_LISP})
set(XSPE_LISP)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/kernel/files.cmake)
set(nx_nvn_kern ${XSPE_LISP})
# 32-bit Horizon (AArch32, NPDM is64 = 0) execution, SVC ABI, Thumb interworking, and ELF32 MOD0/relocation
# Always splice src/isa/arm/a32/wide.lisp before defa.lisp so nx_a32proc runs on every build (not only XSPE_A32_WIDE).
set(nx_a32_wide ${XSPE_A32_FLAT})
if(NOT "${PROJECT_SOURCE_DIR}/src/isa/arm/a32/wide.lisp" IN_LIST nx_a32_wide)
    list(FIND nx_a32_wide "${PROJECT_SOURCE_DIR}/src/isa/arm/a32/defa.lisp" _nx_a32_defa_idx)
    if(_nx_a32_defa_idx GREATER_EQUAL 0)
        list(INSERT nx_a32_wide ${_nx_a32_defa_idx} "${PROJECT_SOURCE_DIR}/src/isa/arm/a32/wide.lisp")
    endif()
endif()
if(XSPE_A32 AND XSPE_DEV_GPU_NVGPU_GM20B)
    xspe_eval_test(nx_a32proc ${XSPE_CORE} ${XSPE_BUILD_LISP} ${XSPE_LIB} ${XSPE_A64_EL0} ${nx_a32_wide}
        ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B} ${nx_nvn_hz} ${nx_nvn_kern}
        ${CMAKE_CURRENT_LIST_DIR}/a32proc.lisp)
endif()
set(XSPE_LISP)
# nn with the Switch's NVN hooks, as src/sys/nx/machine.cmake loads it, in a build of each machine
set(XSPE_NN_HOOK_AREAS_SAVED ${XSPE_NN_HOOK_AREAS})
set(XSPE_NN_HOOK_AREAS sys/nx/nvn)
include(${PROJECT_SOURCE_DIR}/src/os/horizon/nn/files.cmake)
set(XSPE_NN_HOOK_AREAS ${XSPE_NN_HOOK_AREAS_SAVED})
set(nx_nvn_nn ${XSPE_LISP})
set(XSPE_LISP ${XSPE_LISP_SAVED})
foreach(t dev que st draw copy sync win)
    xspe_eval_test(nx_nvn_${t} ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
        ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp ${CMAKE_CURRENT_LIST_DIR}/nvn${t}.lisp)
endforeach()
# the nn hooks as an outside tool collects them (tools/ipclist --hooks on src/os/horizon/nn and src/sys/nx/nvn)
# against ctil's table of them
find_program(XSPE_PYTHON3 python3)
add_test(NAME nx_hooklist
    COMMAND ${CMAKE_COMMAND} -DCTIL=$<TARGET_FILE:ctil> ${xspe_test_caches} -DCTIL_OPTS=@${xspe_ctil_optdir}/nx_hooklist.rsp -DPYTHON=${XSPE_PYTHON3} -DMODE=--hooks
        -DIPCLIST=${PROJECT_SOURCE_DIR}/tools/ipclist/ipclist.py
        "-DDIR=${PROJECT_SOURCE_DIR}/src/os/horizon/nn;${PROJECT_SOURCE_DIR}/src/sys/nx/nvn"
        "-DINPUT=${XSPE_CORE};${XSPE_LIB};${XSPE_A64_EL0};${XSPE_NVMME_MME};${XSPE_DEV_GPU_NVGPU_GM20B};${nx_nvn_hz};${nx_nvn_kern};${nx_nvn_nn};${CMAKE_CURRENT_LIST_DIR}/hooklist.lisp"
        -DOUT=${CMAKE_CURRENT_BINARY_DIR} -P ${PROJECT_SOURCE_DIR}/tests/os/horizon/ipclist.cmake)
set_tests_properties(nx_hooklist PROPERTIES PASS_REGULAR_EXPRESSION "PASS")
# the trace at --log 4 of the NVN lookups (nvnBootstrapLoader, nvnDeviceGetProcAddress): a line for each one
# that gives 0, with its name, x30 and why, and the counts one time
xspe_eval_test(nx_nvn_trace ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvntrace.lisp)
# the state objects' getters (src/sys/nx/nvn/stateget.lisp) and the debug calls (debug.lisp), called and
# looked up
xspe_eval_test(nx_nvn_get ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnget.lisp)
# the command buffer's binds into the driver's constant banks (src/sys/nx/nvn/cmdbind.lisp, bank.lisp), its
# dynamic state and its fields (cmdstate.lisp), run through the 3D engine
xspe_eval_test(nx_nvn_bind ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvnbind.lisp)
# the command buffer's other work (src/sys/nx/nvn/cmdwork.lisp): clears, reports, texture draws, transform
# feedback, copied commands and downsamples, run through the 3D and copy engines
xspe_eval_test(nx_nvn_work ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvnwork.lisp)
# the device's handles, timestamps and hints, its command and message buffers, and the events' getters
# (src/sys/nx/nvn/devext.lisp), each through its hook's trap
xspe_eval_test(nx_nvn_devx ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvndevx.lisp)
# the state objects' other fields: the advanced blend modes and the multisample extras (src/sys/nx/nvn/stateext.lisp),
# each through its hook's trap, and their bind through the 3D engine; the sync's and the window's debug labels
xspe_eval_test(nx_nvn_stx ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvnstx.lisp)
# the Switch 2's DLSS: the network builder, the network and the parameters (src/sys/nx/nvn/dlss.lisp), each through
# its hook's trap
xspe_eval_test(nx_nvn_dlss ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvndlss.lisp)
# the texture builder, texture, texture view and texture pool calls (src/sys/nx/nvn/texture.lisp)
xspe_eval_test(nx_nvn_tex ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvntex.lisp)
# the sampler builder, sampler and sampler pool calls (src/sys/nx/nvn/sampler.lisp)
xspe_eval_test(nx_nvn_smp ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnsmp.lisp)
# the memory pool and buffer calls (src/sys/nx/nvn/pool.lisp)
xspe_eval_test(nx_nvn_pool ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnpool.lisp)
# the program builder, program and queue calls (src/sys/nx/nvn/progqueue.lisp)
xspe_eval_test(nx_nvn_pq ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnpq.lisp)
# NVNcommandBuffer out-of-memory callbacks through guest A64 code (src/sys/nx/nvn/emit.lisp,
# src/os/horizon/nn/dispatch.lisp)
xspe_eval_test(nx_nvn_cbmem ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_NVMME_MME} ${XSPE_DEV_GPU_NVGPU_GM20B}
    ${nx_nvn_hz} ${nx_nvn_kern} ${nx_nvn_nn} ${CMAKE_CURRENT_LIST_DIR}/nvnhelp.lisp
    ${CMAKE_CURRENT_LIST_DIR}/nvncbmem.lisp)
# Switch shipped-shader container scanner (src/sys/nx/shipped.lisp)
xspe_eval_test(nx_shipped_shaders ${XSPE_CORE} ${XSPE_LIB} ${XSPE_A64_EL0} ${XSPE_HORIZON}
    ${PROJECT_SOURCE_DIR}/src/sys/nx/package.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/shipped.lisp
    ${CMAKE_CURRENT_LIST_DIR}/shipped_shaders.lisp)
# Exact-mode shader host policy (gpuvk-sm53.lisp, ounce/gpuvk-sm86.lisp): :hle uses *-any*, :mle and :lle use exact
xspe_eval_test(nx_shader_hosts_hle ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/shader_hosts_stub.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-sm53.lisp ${CMAKE_CURRENT_LIST_DIR}/shader_hosts_sm53.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/ounce/gpuvk-sm86.lisp ${CMAKE_CURRENT_LIST_DIR}/shader_hosts.lisp)
xspe_eval_test(nx_shader_hosts_mle ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/mode_mle.lisp
    ${CMAKE_CURRENT_LIST_DIR}/shader_hosts_stub.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-sm53.lisp ${CMAKE_CURRENT_LIST_DIR}/shader_hosts_sm53.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/ounce/gpuvk-sm86.lisp ${CMAKE_CURRENT_LIST_DIR}/shader_hosts.lisp)
xspe_eval_test(nx_shader_hosts_lle ${XSPE_CORE} ${CMAKE_CURRENT_LIST_DIR}/mode_lle.lisp
    ${CMAKE_CURRENT_LIST_DIR}/shader_hosts_stub.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/nx/gpuvk-sm53.lisp ${CMAKE_CURRENT_LIST_DIR}/shader_hosts_sm53.lisp
    ${PROJECT_SOURCE_DIR}/src/sys/ounce/gpuvk-sm86.lisp ${CMAKE_CURRENT_LIST_DIR}/shader_hosts.lisp)
