# SPDX-License-Identifier: GPL-3.0-or-later
# An SD card: of memory (sdcard.lisp), its commands, registers and blocks, over
# a block medium of src/dev/storage/blk (a machine lists dev/storage/blk before it),
# or of IO functions (sdio.lisp), a device of the machine's behind it. An SD
# host controller (src/dev/storage/sdhci) drives it.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sdcard.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sdio.lisp)
