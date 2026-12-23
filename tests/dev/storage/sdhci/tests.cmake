# SPDX-License-Identifier: GPL-3.0-or-later
# A card of IO functions (src/dev/storage/sdcard/sdio.lisp) behind the SD host controller (src/dev/storage/sdhci): dev_sdio
# evaluates sdio.lisp, lower_dev_sdio lowers it and runs it. Both print the same.
set(xspe_sdio_saved ${XSPE_LISP})
set(XSPE_LISP)
foreach(area dev/dev dev/storage/blk dev/storage/sdcard dev/storage/sdhci)
    include(${PROJECT_SOURCE_DIR}/src/${area}/files.cmake)
endforeach()
set(xspe_sdio_files ${XSPE_LISP})
set(XSPE_LISP ${xspe_sdio_saved})
set(dev_sdio ${XSPE_CORE} ${XSPE_LIB} ${xspe_sdio_files} ${CMAKE_CURRENT_LIST_DIR}/sdio.lisp)
xspe_eval_test(dev_sdio ${dev_sdio} ${CMAKE_CURRENT_LIST_DIR}/run.lisp)
xspe_lower_run(lower_dev_sdio dev_sdio ${dev_sdio})
