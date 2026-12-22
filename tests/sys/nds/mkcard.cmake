# SPDX-License-Identifier: GPL-3.0-or-later
# nds_arm7_card's card image, made from this directory's assembly (no game content): llvm-mc assembles card9.s
# (ARMv5TE) and card7.s (ARMv4T), llvm-objcopy takes each text section as its program, and card.s puts them behind
# a DS card header. The header's CRC-16 (the BIOS's, polynomial A001h reflected, from FFFFh) covers its first 15Eh
# bytes: card.s is assembled once with CRC 0, the CRC worked out here, then again with it.
# -DMC= -DOBJCOPY= -DSRC= -DOUT=: OUT/arm7.nds, nds_sdk_card's OUT/sdk.nds, and nds_rec's OUT/rec.nds (rec9.s, rec7.s) and the window tests'
# OUT/show.nds (show9.s, rec7.s) the same way.
cmake_minimum_required(VERSION 3.28)
function(run)
    execute_process(COMMAND ${ARGN} RESULT_VARIABLE rc OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT rc EQUAL 0)
        message(FATAL_ERROR "${ARGN}: ${rc}\n${out}${err}")
    endif()
endfunction()
file(MAKE_DIRECTORY ${OUT})
# one card: its ARM9 and ARM7 programs assembled as card9.bin and card7.bin, which card.s takes, then the card
# NAME.nds (DEFS: card.s's other --defsym)
function(card_of name arm9 arm7 defs)
    foreach(p ${arm9}:card9:armv5te ${arm7}:card7:armv4t)
        string(REPLACE ":" ";" p ${p})
        list(GET p 0 src)
        list(GET p 1 bin)
        list(GET p 2 arch)
        run(${MC} --triple=${arch}-none-eabi -filetype=obj ${defs} -o ${OUT}/${bin}.o ${SRC}/${src}.s)
        run(${OBJCOPY} -O binary --only-section=.text ${OUT}/${bin}.o ${OUT}/${bin}.bin)
    endforeach()
    function(card crc)
        run(${MC} --triple=armv4t-none-eabi -filetype=obj -I ${OUT} --defsym=CRC=${crc} ${defs} -o ${OUT}/card.o
            ${SRC}/card.s)
        run(${OBJCOPY} -O binary --only-section=.text ${OUT}/card.o ${OUT}/${name}.nds)
    endfunction()
    card(0)
    file(READ ${OUT}/${name}.nds hex LIMIT 350 HEX)
    set(crc 65535)
    string(LENGTH "${hex}" n)
    math(EXPR last "${n} - 2")
    foreach(i RANGE 0 ${last} 2)
        string(SUBSTRING "${hex}" ${i} 2 b)
        math(EXPR crc "${crc} ^ 0x${b}")
        foreach(bit RANGE 7)
            math(EXPR low "${crc} & 1")
            math(EXPR crc "${crc} >> 1")
            if(low)
                math(EXPR crc "${crc} ^ 0xA001")
            endif()
        endforeach()
    endforeach()
    card(${crc})
endfunction()
card_of(arm7 card9 card7 "")
# nds_arm7_dma's: the ARM7's DMA channels, dma7.s (rec7.s's loop as the ARM9's program)
card_of(dma rec7 dma7 "")
# the same programs, the ARM9's with an SDK's module parameters: which ARM7 a mode runs (nds_sdk_card)
card_of(sdk card9 card7 --defsym=SDK=1)
# nds_arm7_rtc's: the RTC's interrupts and its date set, rtc7.s (rec7.s's loop as the ARM9's program)
card_of(rtc rec7 rtc7 "")
card_of(rec rec9 rec7 --defsym=REC=1)
# nds_arm7_capture's: the sound capture units, cap7.s (rec7.s's loop as the ARM9's program)
card_of(capture rec7 cap7 "")
# the window tests' card (tests/window/screens.cmake): a picture on each screen, show9.s; rec7.s's ARM7 waits
card_of(show show9 rec7 --defsym=SHOW=1)
# nds_gba_slot's: the empty GBA slot, read by both CPUs, slot9.s and slot7.s
card_of(slot slot9 slot7 "")
# nds_card_owner's: the card slot by EXMEMCNT's bit 11, asked by both CPUs, owner9.s and owner7.s
card_of(owner owner9 owner7 "")
# nds_arm7_vram's: the VRAM banks C and D the ARM7's, vram9.s and vram7.s
card_of(vram vram9 vram7 "")
# nds_save_file's: the card's save memory, save7.s (rec7.s's loop as the ARM9's program)
card_of(save rec7 save7 "")
# the same for the chips with one address byte, three, and the flash's write command
card_of(save1 rec7 save7 --defsym=ABYTES=1)
card_of(save3 rec7 save7 --defsym=ABYTES=3)
card_of(savef rec7 save7 "--defsym=ABYTES=3;--defsym=WR=10")
