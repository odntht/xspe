# SPDX-License-Identifier: GPL-3.0-or-later
# The Nintendo DS machine (README.md), in load order: the board's constants, its clock and interrupts, the VRAM
# banks, the memory map, the timers, the GPU glue (gpu.lisp), the DMA, the card
# (its encryption, its loader, its slot), the GBA slot's cartridge, the display's timing, the registers, the ARM9 and
# its run loop, the direct boot. The HLE BIOS (bios/) and the HLE ARM7 (arm7/) are their own areas; the entry
# (main.lisp) is XSPE_MACHINE_MAIN.
list(APPEND XSPE_LISP
    ${CMAKE_CURRENT_LIST_DIR}/../../lib/savefile.lisp
    ${CMAKE_CURRENT_LIST_DIR}/package.lisp
    ${CMAKE_CURRENT_LIST_DIR}/params.lisp
    ${CMAKE_CURRENT_LIST_DIR}/sched.lisp
    ${CMAKE_CURRENT_LIST_DIR}/vram.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bus.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gpu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bands.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dma.lisp
    ${CMAKE_CURRENT_LIST_DIR}/key1.lisp
    ${CMAKE_CURRENT_LIST_DIR}/card.lisp
    ${CMAKE_CURRENT_LIST_DIR}/save.lisp
    ${CMAKE_CURRENT_LIST_DIR}/gbaslot.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/lcd.lisp
    ${CMAKE_CURRENT_LIST_DIR}/ipc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/io.lisp
    ${CMAKE_CURRENT_LIST_DIR}/spi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/rtc.lisp
    ${CMAKE_CURRENT_LIST_DIR}/wifi.lisp
    ${CMAKE_CURRENT_LIST_DIR}/io7.lisp
    ${CMAKE_CURRENT_LIST_DIR}/bus7.lisp
    ${CMAKE_CURRENT_LIST_DIR}/dma7.lisp
    ${CMAKE_CURRENT_LIST_DIR}/arm7cpu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/cpu.lisp
    ${CMAKE_CURRENT_LIST_DIR}/boot.lisp
    ${CMAKE_CURRENT_LIST_DIR}/coldboot.lisp)
